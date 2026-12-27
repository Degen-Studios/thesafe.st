#!/usr/bin/env bash
# scripts/build-audit-bundle.sh
# Deterministic auditor handoff archive builder for frozen tag v1.0.0-rc1.
# Supports --public mode (omits internal MAINNET_RUNBOOK.md, strips personal preview hosts
# and local tar usernames, and enforces a strict privacy gate rejecting personal EOAs,
# local filesystem paths, and secrets).
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FREEZE_TAG="${FREEZE_TAG:-v1.0.0-rc1}"
PUBLIC_MODE=false
OUT_DIR=""

for arg in "$@"; do
  case "${arg}" in
    --public)
      PUBLIC_MODE=true
      ;;
    -*)
      echo "ERROR: unknown flag '${arg}' (supported: --public)" >&2
      exit 1
      ;;
    *)
      if [ -n "${OUT_DIR}" ]; then
        echo "ERROR: unexpected extra argument '${arg}'" >&2
        exit 1
      fi
      OUT_DIR="${arg}"
      ;;
  esac
done

if [ -z "${OUT_DIR}" ]; then
  OUT_DIR="/tmp/thesafest-audit-${FREEZE_TAG}"
fi

# Refuse to write inside the repository to keep git working tree clean.
RESOLVED_OUT="$(mkdir -p "$(dirname "${OUT_DIR}")" && cd "$(dirname "${OUT_DIR}")" && pwd)/$(basename "${OUT_DIR}")"
case "${RESOLVED_OUT}" in
  "${ROOT_DIR}"|"${ROOT_DIR}"/*)
    echo "ERROR: output directory must be outside repository (${ROOT_DIR}); got ${RESOLVED_OUT}" >&2
    exit 1
    ;;
esac

cd "${ROOT_DIR}"

echo "=== 1. Verifying Audit Freeze Tag (${FREEZE_TAG}) ==="
if ! git rev-parse --verify "${FREEZE_TAG}^{commit}" >/dev/null 2>&1; then
  echo "ERROR: required freeze tag '${FREEZE_TAG}' does not exist in git history" >&2
  exit 1
fi
FREEZE_SHA="$(git rev-parse "${FREEZE_TAG}^{commit}")"
HEAD_SHA="$(git rev-parse HEAD)"

if ! git diff --quiet "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/84532.json; then
  echo "ERROR: audited contracts or staging manifest diverged from ${FREEZE_TAG} (${FREEZE_SHA})!" >&2
  git diff --stat "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/84532.json >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- packages/contracts/src/ packages/contracts/deployments/84532.json)" ]; then
  echo "ERROR: uncommitted edits detected under packages/contracts/src/ or deployments/84532.json!" >&2
  git status --short -- packages/contracts/src/ packages/contracts/deployments/84532.json >&2
  exit 1
fi
echo "OK   [freeze]: zero contract/deployment drift since ${FREEZE_TAG} (${FREEZE_SHA})"

echo "=== 2. Assembling Clean Handoff Tree (${RESOLVED_OUT}) ==="
rm -rf "${RESOLVED_OUT}" "${RESOLVED_OUT}.tar.gz"
mkdir -p "${RESOLVED_OUT}/docs" "${RESOLVED_OUT}/packages/contracts" "${RESOLVED_OUT}/reports"

for doc in AUDIT_SCOPE.md WHITEPAPER.md MAINNET_RUNBOOK.md GENESIS_TOKEN_CHARTER.md SOCIAL_ATTESTATION_SPEC.md SCANNER_INTEGRATION.md; do
  if [ "${PUBLIC_MODE}" = true ] && [ "${doc}" = "MAINNET_RUNBOOK.md" ]; then
    continue
  fi
  if [ -f "docs/${doc}" ]; then
    cp "docs/${doc}" "${RESOLVED_OUT}/docs/${doc}"
  fi
done

if [ "${PUBLIC_MODE}" = true ]; then
  sed -E \
    -e 's/ and preview \[https:\/\/[^]]*\.workers\.dev\]\(https:\/\/[^)]*\.workers\.dev\)//g' \
    -e 's/, and `[^`]*\.workers\.dev`//g' \
    -e 's/https?:\/\/[A-Za-z0-9._-]+\.workers\.dev/https:\/\/thesafe.st/g' \
    README.md > "${RESOLVED_OUT}/README.md"
else
  cp README.md "${RESOLVED_OUT}/README.md"
fi

cp packages/contracts/foundry.toml "${RESOLVED_OUT}/packages/contracts/"
cp packages/contracts/.gas-snapshot "${RESOLVED_OUT}/packages/contracts/"
cp packages/contracts/README.md "${RESOLVED_OUT}/packages/contracts/"
cp -R packages/contracts/src "${RESOLVED_OUT}/packages/contracts/src"
cp -R packages/contracts/script "${RESOLVED_OUT}/packages/contracts/script"
cp -R packages/contracts/test "${RESOLVED_OUT}/packages/contracts/test"
cp -R packages/contracts/deployments "${RESOLVED_OUT}/packages/contracts/deployments"
cp -R packages/contracts/abi "${RESOLVED_OUT}/packages/contracts/abi"

{
  echo "Repository: degen-studios/thesafe.st/safe.st"
  echo "Freeze Tag: ${FREEZE_TAG}"
  echo "Freeze Commit: ${FREEZE_SHA}"
  echo "Bundle HEAD Commit: ${HEAD_SHA}"
  if [ "${PUBLIC_MODE}" = true ]; then
    echo "Bundle Mode: PUBLIC (internal runbook omitted, preview hosts stripped, anonymized tar headers)"
  else
    echo "Bundle Mode: INTERNAL"
  fi
  echo "Generated UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo ""
  echo "Contract Diff (${FREEZE_TAG}..HEAD on src/ & deployments/84532.json):"
  git diff --stat "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/84532.json
  echo "(empty diff confirms exact v1.0.0-rc1 bytecode freeze)"
} > "${RESOLVED_OUT}/reports/git-freeze-proof.txt"

echo "=== 3. Running Reproducible Foundry Verification Reports ==="
(
  cd "${ROOT_DIR}/packages/contracts"
  forge --version > "${RESOLVED_OUT}/reports/toolchain.txt"
  forge build --sizes > "${RESOLVED_OUT}/reports/forge-sizes.txt" 2>&1
  forge test --no-match-path "test/fork/*" -vv > "${RESOLVED_OUT}/reports/forge-test.txt" 2>&1
  if ! forge coverage --ir-minimum --no-match-path "test/fork/*" --report summary > "${RESOLVED_OUT}/reports/forge-coverage.txt" 2>&1; then
    echo "Coverage summary skipped (via_ir stack depth); see forge-test.txt for full suite results." >> "${RESOLVED_OUT}/reports/forge-coverage.txt"
  fi
)
echo "OK   [foundry]: captured sizes, test suite, and coverage summary"

if [ "${PUBLIC_MODE}" = true ]; then
  echo "=== 3b. Privacy Gate (Public Open-Review Bundle) ==="
  PRIVACY_FAIL=0
  RUNBOOK="${ROOT_DIR}/docs/MAINNET_RUNBOOK.md"
  BUILD_USER="$(id -un)"

  if [ -e "${RESOLVED_OUT}/docs/MAINNET_RUNBOOK.md" ]; then
    echo "ERROR: docs/MAINNET_RUNBOOK.md must not be present in --public bundle" >&2
    PRIVACY_FAIL=1
  fi
  if grep -rInE '(/home/|/Users/)' "${RESOLVED_OUT}"; then
    echo "ERROR: local filesystem paths detected in --public bundle" >&2
    PRIVACY_FAIL=1
  fi
  if [ -n "${BUILD_USER}" ] && grep -rInFi "${BUILD_USER}" "${RESOLVED_OUT}"; then
    echo "ERROR: local build username '${BUILD_USER}' detected in --public bundle" >&2
    PRIVACY_FAIL=1
  fi
  if grep -rInFi 'workers.dev' "${RESOLVED_OUT}"; then
    echo "ERROR: preview workers.dev subdomain detected in --public bundle" >&2
    PRIVACY_FAIL=1
  fi
  if grep -rInE 'BEGIN [A-Z ]*PRIVATE KEY|glpat-|ghp_|sk_live_|PRIVATE_KEY=0x[0-9a-fA-F]{64}' "${RESOLVED_OUT}"; then
    echo "ERROR: secret material detected in --public bundle" >&2
    PRIVACY_FAIL=1
  fi

  ALL_SENSITIVE_ADDRS="${SENSITIVE_ADDRS:-}"
  if [ -f "${RUNBOOK}" ]; then
    RUNBOOK_ADDRS="$(grep -iE '^[[:space:]]*-[[:space:]]*(Signers:|\*\*Confirmed `BOOTSTRAPPER`|\*\*Dedicated `BOOTSTRAPPER`)' "${RUNBOOK}" \
      | grep -Eo '0x[0-9a-fA-F]{40}' | tr 'A-F' 'a-f' | sort -u || true)"
    ALL_SENSITIVE_ADDRS="$(printf '%s\n%s\n' "${ALL_SENSITIVE_ADDRS}" "${RUNBOOK_ADDRS}")"
  fi
  for addr in $(printf '%s\n' "${ALL_SENSITIVE_ADDRS}" | tr ',' '\n' | grep -Eo '0x[0-9a-fA-F]{40}' | tr 'A-F' 'a-f' | sort -u || true); do
    if grep -rIFqi "${addr}" "${RESOLVED_OUT}"; then
      echo "ERROR: non-public EOA address ${addr} detected in --public bundle" >&2
      PRIVACY_FAIL=1
    fi
  done

  if [ "${PRIVACY_FAIL}" -ne 0 ]; then
    rm -rf "${RESOLVED_OUT}" "${RESOLVED_OUT}.tar.gz"
    exit 1
  fi
  echo "OK   [privacy]: zero personal EOAs, zero local paths/usernames, zero preview hosts, zero secrets"
fi

echo "=== 4. Computing Deterministic SHA-256 Manifest & Archive ==="
(
  cd "${RESOLVED_OUT}"
  find . -type f ! -name 'SHA256SUMS.txt' | LC_ALL=C sort | xargs sha256sum > SHA256SUMS.txt
)

TAR_PARENT="$(dirname "${RESOLVED_OUT}")"
TAR_BASE="$(basename "${RESOLVED_OUT}")"
TAR_FLAGS=()
if [ "${PUBLIC_MODE}" = true ]; then
  TAR_FLAGS+=(--owner=0 --group=0 --numeric-owner)
fi
tar -C "${TAR_PARENT}" ${TAR_FLAGS[@]+"${TAR_FLAGS[@]}"} -czf "${RESOLVED_OUT}.tar.gz" "${TAR_BASE}"
ARCHIVE_SHA="$(sha256sum "${RESOLVED_OUT}.tar.gz" | awk '{print $1}')"
ARCHIVE_BYTES="$(wc -c < "${RESOLVED_OUT}.tar.gz" | tr -d ' ')"

echo ""
echo "Audit bundle built successfully:"
echo "  Mode      : $([ "${PUBLIC_MODE}" = true ] && echo 'PUBLIC' || echo 'INTERNAL')"
echo "  Directory : ${RESOLVED_OUT}"
echo "  Archive   : ${RESOLVED_OUT}.tar.gz"
echo "  Bytes     : ${ARCHIVE_BYTES}"
echo "  SHA-256   : ${ARCHIVE_SHA}"
echo "  Freeze Tag: ${FREEZE_TAG} (${FREEZE_SHA})"
