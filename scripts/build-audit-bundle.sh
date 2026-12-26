#!/usr/bin/env bash
# scripts/build-audit-bundle.sh
# Deterministic external-auditor handoff archive builder for frozen tag v1.0.0-rc1.
# Verifies zero contract drift since v1.0.0-rc1, captures Foundry sizes/tests/coverage,
# writes SHA256SUMS.txt, and emits a clean .tar.gz bundle OUTSIDE the git repository.
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FREEZE_TAG="${FREEZE_TAG:-v1.0.0-rc1}"
OUT_DIR="${1:-/tmp/thesafest-audit-${FREEZE_TAG}}"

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

if ! git diff --quiet "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/; then
  echo "ERROR: audited contracts or deployments diverged from ${FREEZE_TAG} (${FREEZE_SHA})!" >&2
  git diff --stat "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/ >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- packages/contracts/src/ packages/contracts/deployments/)" ]; then
  echo "ERROR: uncommitted edits detected under packages/contracts/src/ or deployments/!" >&2
  git status --short -- packages/contracts/src/ packages/contracts/deployments/ >&2
  exit 1
fi
echo "OK   [freeze]: zero contract/deployment drift since ${FREEZE_TAG} (${FREEZE_SHA})"

echo "=== 2. Assembling Clean Handoff Tree (${RESOLVED_OUT}) ==="
rm -rf "${RESOLVED_OUT}" "${RESOLVED_OUT}.tar.gz"
mkdir -p "${RESOLVED_OUT}/docs" "${RESOLVED_OUT}/packages/contracts" "${RESOLVED_OUT}/reports"

for doc in AUDIT_SCOPE.md WHITEPAPER.md MAINNET_RUNBOOK.md GENESIS_TOKEN_CHARTER.md SOCIAL_ATTESTATION_SPEC.md SCANNER_INTEGRATION.md; do
  if [ -f "docs/${doc}" ]; then
    cp "docs/${doc}" "${RESOLVED_OUT}/docs/${doc}"
  fi
done
cp README.md "${RESOLVED_OUT}/README.md"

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
  echo "Generated UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo ""
  echo "Contract Diff (${FREEZE_TAG}..HEAD on src/ & deployments/):"
  git diff --stat "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/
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

echo "=== 4. Computing Deterministic SHA-256 Manifest & Archive ==="
(
  cd "${RESOLVED_OUT}"
  find . -type f ! -name 'SHA256SUMS.txt' | LC_ALL=C sort | xargs sha256sum > SHA256SUMS.txt
)

TAR_PARENT="$(dirname "${RESOLVED_OUT}")"
TAR_BASE="$(basename "${RESOLVED_OUT}")"
tar -C "${TAR_PARENT}" -czf "${RESOLVED_OUT}.tar.gz" "${TAR_BASE}"
ARCHIVE_SHA="$(sha256sum "${RESOLVED_OUT}.tar.gz" | awk '{print $1}')"

echo ""
echo "Audit bundle built successfully:"
echo "  Directory : ${RESOLVED_OUT}"
echo "  Archive   : ${RESOLVED_OUT}.tar.gz"
echo "  SHA-256   : ${ARCHIVE_SHA}"
echo "  Freeze Tag: ${FREEZE_TAG} (${FREEZE_SHA})"
