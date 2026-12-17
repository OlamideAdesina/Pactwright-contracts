#!/usr/bin/env bash
# Offline unit tests for scripts/verify-deployment.sh using a stubbed stellar CLI.
# Verifies OK, MISMATCH, fetch failure, empty env values, pubnet refusal, and bad args.
set -euo pipefail
cd "$(dirname "$0")/.."

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

sha256() {
  (command -v sha256sum >/dev/null 2>&1 && sha256sum "$1" || shasum -a 256 "$1") | awk '{print $1}'
}

# Create deterministic fake WASM payloads and record their hashes.
printf 'fake-pact-wasm-bytes-v1' > "${tmpdir}/pact.wasm"
printf 'fake-receipt-anchor-wasm-bytes-v1' > "${tmpdir}/anchor.wasm"
PACT_HASH="$(sha256 "${tmpdir}/pact.wasm")"
ANCHOR_HASH="$(sha256 "${tmpdir}/anchor.wasm")"

# Create a stub stellar CLI that serves the fake WASM files by contract ID.
mkdir -p "${tmpdir}/bin" "${tmpdir}/deployments"
cat > "${tmpdir}/bin/stellar" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [ "\${1:-}" != "contract" ] || [ "\${2:-}" != "fetch" ]; then
  echo "unexpected stellar subcommand: \$*" >&2
  exit 1
fi
shift 2
id=""
network=""
out=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    --id|--contract-id) id="\$2"; shift 2 ;;
    --network|-n) network="\$2"; shift 2 ;;
    --out-file|-o) out="\$2"; shift 2 ;;
    *) shift ;;
  esac
done
case "\$id" in
  CPACT_OK) cp "${tmpdir}/pact.wasm" "\$out" ;;
  CANCHOR_OK) cp "${tmpdir}/anchor.wasm" "\$out" ;;
  CFAIL_FETCH) echo "rpc error: contract not found" >&2; exit 1 ;;
  *) echo "unknown contract id: \$id" >&2; exit 1 ;;
esac
EOF
chmod +x "${tmpdir}/bin/stellar"

passed=0
assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FAIL [$label]: expected '$expected', got '$actual'" >&2
    exit 1
  fi
}

assert_contains() {
  local label="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "FAIL [$label]: expected output to contain '$needle', got:" >&2
    echo "$haystack" >&2
    exit 1
  fi
}

# 1. Happy path: both contracts match.
cat > "${tmpdir}/deployments/testnet.env" <<EOF
NETWORK=testnet
PACT_CONTRACT_ID=CPACT_OK
PACT_WASM_HASH=${PACT_HASH}
RECEIPT_ANCHOR_ID=CANCHOR_OK
RECEIPT_ANCHOR_WASM_HASH=${ANCHOR_HASH}
EOF

out="$(PATH="${tmpdir}/bin:${PATH}" DEPLOYMENTS_DIR="${tmpdir}/deployments" scripts/verify-deployment.sh testnet)"
assert_contains "ok: pact line" "pact" "$out"
assert_contains "ok: pact hash" "${PACT_HASH} OK" "$out"
assert_contains "ok: anchor line" "ReceiptAnchor" "$out"
assert_contains "ok: anchor hash" "${ANCHOR_HASH} OK" "$out"
passed=$((passed + 1))

# 2. Mismatch on pact: prints MISMATCH, still prints ReceiptAnchor OK, exits non-zero.
cat > "${tmpdir}/deployments/mismatch.env" <<EOF
NETWORK=testnet
PACT_CONTRACT_ID=CPACT_OK
PACT_WASM_HASH=0000000000000000000000000000000000000000000000000000000000000000
RECEIPT_ANCHOR_ID=CANCHOR_OK
RECEIPT_ANCHOR_WASM_HASH=${ANCHOR_HASH}
EOF

set +e
out="$(PATH="${tmpdir}/bin:${PATH}" DEPLOYMENTS_DIR="${tmpdir}/deployments" scripts/verify-deployment.sh mismatch 2>&1)"
rc=$?
set -e
assert_eq "mismatch: exit code" "1" "$rc"
assert_contains "mismatch: pact MISMATCH" "${PACT_HASH} MISMATCH" "$out"
assert_contains "mismatch: anchor OK" "${ANCHOR_HASH} OK" "$out"
passed=$((passed + 1))

# 3. Fetch failure: exits non-zero and reports FETCH_FAILED.
cat > "${tmpdir}/deployments/fetchfail.env" <<EOF
NETWORK=testnet
PACT_CONTRACT_ID=CFAIL_FETCH
PACT_WASM_HASH=${PACT_HASH}
RECEIPT_ANCHOR_ID=CANCHOR_OK
RECEIPT_ANCHOR_WASM_HASH=${ANCHOR_HASH}
EOF

set +e
out="$(PATH="${tmpdir}/bin:${PATH}" DEPLOYMENTS_DIR="${tmpdir}/deployments" scripts/verify-deployment.sh fetchfail 2>&1)"
rc=$?
set -e
assert_eq "fetchfail: exit code" "1" "$rc"
assert_contains "fetchfail: pact FETCH_FAILED" "FETCH_FAILED" "$out"
assert_contains "fetchfail: anchor OK" "${ANCHOR_HASH} OK" "$out"
passed=$((passed + 1))

# 4. Empty value in env file: exits non-zero with clear message.
cat > "${tmpdir}/deployments/emptyval.env" <<EOF
NETWORK=testnet
PACT_CONTRACT_ID=CPACT_OK
PACT_WASM_HASH=
RECEIPT_ANCHOR_ID=CANCHOR_OK
RECEIPT_ANCHOR_WASM_HASH=${ANCHOR_HASH}
EOF

set +e
out="$(PATH="${tmpdir}/bin:${PATH}" DEPLOYMENTS_DIR="${tmpdir}/deployments" scripts/verify-deployment.sh emptyval 2>&1)"
rc=$?
set -e
assert_eq "emptyval: exit code" "1" "$rc"
assert_contains "emptyval: names missing key" "PACT_WASM_HASH" "$out"
passed=$((passed + 1))

# 5. Real deployments/pubnet.env: refuses with clear message.
set +e
out="$(scripts/verify-deployment.sh pubnet 2>&1)"
rc=$?
set -e
assert_eq "pubnet: exit code" "1" "$rc"
assert_contains "pubnet: clear refusal" "refusing to verify pubnet" "$out"
passed=$((passed + 1))

# 6. Unknown network file: exits non-zero.
set +e
out="$(scripts/verify-deployment.sh nonexistent 2>&1)"
rc=$?
set -e
assert_eq "unknown: exit code" "1" "$rc"
assert_contains "unknown: not found" "not found" "$out"
passed=$((passed + 1))

# 7. Missing argument: exits non-zero with usage.
set +e
out="$(scripts/verify-deployment.sh 2>&1)"
rc=$?
set -e
assert_eq "no-args: exit code" "2" "$rc"
assert_contains "no-args: usage" "usage:" "$out"
passed=$((passed + 1))

echo "test-verify-deployment.sh: ${passed} passed."
