#!/usr/bin/env bash
# scripts/check-hygiene.sh
# Mechanical repository quality ratchet:
# 1. Enforces the 750-line cap across Solidity, Rust, TypeScript, JavaScript, and shell code files.
# 2. Enforces workspace-relative path headers on line 1 of all Solidity files.
# 3. Rejects em-dashes and en-dashes in contracts, scripts, CI config, and contract docs.
# 4. Verifies rug-resistant compliance language (rejects unqualified risk-free/rug-proof claims).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

FAIL=0

echo "=== 1. Checking 750-line file size cap ==="
while IFS= read -r -d '' file; do
  lines=$(wc -l < "${file}")
  if [ "${lines}" -gt 750 ]; then
    echo "ERROR: ${file} has ${lines} lines (exceeds 750-line cap)"
    FAIL=1
  fi
done < <(find packages/contracts/src packages/contracts/script packages/contracts/test packages/contracts/scripts apps scripts \
  -type f \( -name '*.sol' -o -name '*.rs' -o -name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.sh' \) -print0 2>/dev/null)

echo "=== 2. Checking Solidity workspace-relative line-1 headers ==="
while IFS= read -r -d '' file; do
  first=$(head -n 1 "${file}")
  expected="// ${file}"
  if [ "${first}" != "${expected}" ]; then
    echo "ERROR: ${file} line 1 mismatch (got '${first}', expected '${expected}')"
    FAIL=1
  fi
done < <(find packages/contracts/src packages/contracts/script packages/contracts/test -type f -name '*.sol' -print0)

echo "=== 3. Checking for em-dashes and en-dashes ==="
EM_DASH=$'\xe2\x80\x94'
EN_DASH=$'\xe2\x80\x93'
if grep -rnE "${EM_DASH}|${EN_DASH}" packages/contracts/src packages/contracts/script packages/contracts/test packages/contracts/scripts packages/contracts/README.md scripts .gitlab-ci.yml; then
  echo "ERROR: em-dash or en-dash found"
  FAIL=1
fi

echo "=== 4. Checking compliance language ==="
if grep -rniE 'risk-free|rug-proof' packages/contracts/src packages/contracts/README.md | grep -viE 'never|not'; then
  echo "ERROR: unqualified risk-free or rug-proof claim found"
  FAIL=1
fi

if [ "${FAIL}" -ne 0 ]; then
  echo "Hygiene ratchet FAILED."
  exit 1
fi

echo "Hygiene ratchet PASSED."
