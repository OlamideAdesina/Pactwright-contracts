#!/usr/bin/env bash
# Verify that the on-chain WASM of each deployed Pactwright contract matches the hash
# recorded in deployments/<network>.env. ROADMAP C-40 (issue #84).
#
#   scripts/verify-deployment.sh <testnet|pubnet>
#
# Prints one line per contract (`pact`, `ReceiptAnchor`) with its on-chain SHA-256 hash
# and `OK` or `MISMATCH`. Exits non-zero on any mismatch, fetch error, or empty/missing
# value in deployments/<network>.env.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
  echo "usage: scripts/verify-deployment.sh <network>" >&2
  exit 2
fi

target="$1"
if [[ ! "$target" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "error: invalid network name '$target'" >&2
  exit 2
fi

deployments_dir="${DEPLOYMENTS_DIR:-deployments}"
envfile="${deployments_dir}/${target}.env"
if [ ! -f "$envfile" ]; then
  echo "error: $envfile not found" >&2
  exit 1
fi

# Clear variables before sourcing so the caller's environment cannot mask empty values.
NETWORK=""
PACT_CONTRACT_ID=""
PACT_WASM_HASH=""
RECEIPT_ANCHOR_ID=""
RECEIPT_ANCHOR_WASM_HASH=""

# shellcheck disable=SC1090
source "$envfile"

missing=()
for key in NETWORK PACT_CONTRACT_ID PACT_WASM_HASH RECEIPT_ANCHOR_ID RECEIPT_ANCHOR_WASM_HASH; do
  if [ -z "${!key:-}" ]; then
    missing+=("$key")
  fi
done

if [ ${#missing[@]} -gt 0 ]; then
  if [ "$target" = "pubnet" ]; then
    echo "error: refusing to verify pubnet while $envfile has empty values (${missing[*]}): pubnet is not deployed yet" >&2
  else
    echo "error: $envfile has empty required values: ${missing[*]}" >&2
  fi
  exit 1
fi

if ! command -v stellar >/dev/null 2>&1; then
  echo "error: stellar CLI not found in PATH" >&2
  exit 1
fi

sha256() {
  (command -v sha256sum >/dev/null 2>&1 && sha256sum "$1" || shasum -a 256 "$1") | awk '{print $1}'
}

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

failed=0

verify_contract() {
  local name="$1"
  local contract_id="$2"
  local expected="$3"
  local out="${tmpdir}/${name}.wasm"
  local err="${tmpdir}/${name}.err"

  if ! stellar contract fetch --id "$contract_id" --network "$NETWORK" --out-file "$out" 2>"$err"; then
    printf '%-14s %s FETCH_FAILED\n' "$name" "$contract_id"
    if [ -s "$err" ]; then
      sed "s/^/${name}: /" "$err" >&2
    fi
    failed=1
    return 0
  fi

  if [ ! -s "$out" ]; then
    printf '%-14s %s FETCH_FAILED\n' "$name" "$contract_id"
    echo "${name}: fetched WASM for $contract_id on $NETWORK is empty" >&2
    failed=1
    return 0
  fi

  local actual
  actual="$(sha256 "$out")"

  if [ "$actual" = "$expected" ]; then
    printf '%-14s %s OK\n' "$name" "$actual"
  else
    printf '%-14s %s MISMATCH (expected %s)\n' "$name" "$actual" "$expected"
    failed=1
  fi
}

verify_contract "pact" "$PACT_CONTRACT_ID" "$PACT_WASM_HASH"
verify_contract "ReceiptAnchor" "$RECEIPT_ANCHOR_ID" "$RECEIPT_ANCHOR_WASM_HASH"

exit "$failed"
