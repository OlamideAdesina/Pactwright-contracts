#!/usr/bin/env bash
# Verify that the WASM each deployed contract actually runs matches the hash recorded in
# deployments/<network>.env. Issue #84, ROADMAP C-40.
#
#   scripts/verify-deployment.sh <testnet|pubnet>
#
# Read-only: it fetches each contract's WASM with `stellar contract fetch`, hashes the bytes, and
# compares. One line per contract, with the on-chain hash and OK, MISMATCH or ERROR. Exits non-zero
# on any mismatch, on a contract that cannot be fetched, and on an empty value in the env file.
# Needs no keys and writes to no file, so it is safe to run against a live deployment.
set -euo pipefail
cd "$(dirname "$0")/.."

target="${1:?usage: verify-deployment.sh <testnet|pubnet>}"
envfile="deployments/${target}.env"
[ -f "$envfile" ] || { echo "error: $envfile not found" >&2; exit 1; }
# shellcheck disable=SC1090
source "$envfile"

case "$target" in
  testnet) ;;
  pubnet)
    # The pubnet inputs are placeholders until the audit lands (P8-03); say so instead of
    # reporting four unfetchable contracts.
    if [ -z "${PACT_CONTRACT_ID:-}" ] && [ -z "${RECEIPT_ANCHOR_ID:-}" ]; then
      echo "error: $envfile records no contract IDs, so there is nothing to verify on pubnet." >&2
      echo "hint: pubnet deployment follows the audit (ROADMAP P8-03); run scripts/deploy.sh pubnet first." >&2
      exit 1
    fi ;;
  *) echo "error: unknown network '$target' (expected testnet or pubnet)" >&2; exit 1 ;;
esac
[ -n "${NETWORK:-}" ] || { echo "error: $envfile has an empty NETWORK" >&2; exit 1; }
command -v stellar >/dev/null 2>&1 || { echo "error: stellar CLI not found (28.1.0)" >&2; exit 1; }

sha256() { # file -> hex digest of its bytes, same helper scripts/deploy.sh records with
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1"
  else
    shasum -a 256 "$1"
  fi | cut -d' ' -f1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failed=0
check() { # label id_variable recorded_hash_variable download_path
  local label="$1" id_key="$2" hash_key="$3" wasm="$4" err
  local id="${!id_key:-}" recorded="${!hash_key:-}" onchain
  if [ -z "$id" ] || [ -z "$recorded" ]; then
    local empty="$hash_key"
    [ -n "$id" ] || empty="$id_key"
    printf '%-14s %-9s %s\n' "$label" "ERROR" "$empty is empty in $envfile"
    failed=1
    return 0
  fi
  if ! err="$(stellar contract fetch --id "$id" --network "$NETWORK" --out-file "$wasm" 2>&1)"; then
    local reason="${err##*error: }"
    printf '%-14s %-9s %s\n' "$label" "ERROR" \
      "$id could not be fetched on $NETWORK: ${reason:-stellar contract fetch exited non-zero}"
    failed=1
    return 0
  fi
  if [ "$(od -An -tx1 -N4 "$wasm" | tr -d ' \n')" != "0061736d" ]; then
    printf '%-14s %-9s %s\n' "$label" "ERROR" \
      "$id did not return a WASM binary ($(wc -c < "$wasm" | tr -d ' ') bytes)"
    failed=1
    return 0
  fi
  onchain="$(sha256 "$wasm")"
  if [ "$onchain" = "$recorded" ]; then
    printf '%-14s %-9s %s\n' "$label" "OK" "$id  $onchain"
  else
    printf '%-14s %-9s %s\n' "$label" "MISMATCH" \
      "$id  on-chain $onchain != recorded $recorded"
    failed=1
  fi
  return 0
}

echo "verifying $target against $envfile"
check pact          PACT_CONTRACT_ID          PACT_WASM_HASH          "$work/pact.wasm"
check ReceiptAnchor RECEIPT_ANCHOR_ID         RECEIPT_ANCHOR_WASM_HASH "$work/receipt_anchor.wasm"

[ "$failed" = 0 ] || { echo "FAILED: the recorded hashes do not describe what is deployed." >&2; exit 1; }
echo "all recorded hashes match the deployed WASM."
