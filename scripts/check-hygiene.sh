#!/usr/bin/env bash
# scripts/check-hygiene.sh
# Mechanical repository quality ratchet:
# 1. Enforces the 750-line cap across Solidity, Rust, TypeScript, Svelte, JavaScript, and shell code files.
# 2. Enforces workspace-relative path headers on line 1 of Solidity and Rust source files.
# 3. Rejects em-dashes and en-dashes across source, scripts, CI config, and docs.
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
done < <(find packages/contracts/src packages/contracts/script packages/contracts/test packages/contracts/scripts apps/api/src apps/web/src scripts \
  -type f \( -name '*.sol' -o -name '*.rs' -o -name '*.ts' -o -name '*.tsx' -o -name '*.svelte' -o -name '*.js' -o -name '*.sh' \) -print0 2>/dev/null)

echo "=== 2. Checking workspace-relative line-1 headers (Solidity & Rust) ==="
while IFS= read -r -d '' file; do
  first=$(head -n 1 "${file}")
  expected="// ${file}"
  if [ "${first}" != "${expected}" ]; then
    echo "ERROR: ${file} line 1 mismatch (got '${first}', expected '${expected}')"
    FAIL=1
  fi
done < <(find packages/contracts/src packages/contracts/script packages/contracts/test apps/api/src \
  -type f \( -name '*.sol' -o -name '*.rs' \) -print0 2>/dev/null)

echo "=== 3. Checking for em-dashes and en-dashes ==="
EM_DASH=$'\xe2\x80\x94'
EN_DASH=$'\xe2\x80\x93'
DASH_TARGETS=()
for p in packages/contracts/src packages/contracts/script packages/contracts/test packages/contracts/scripts packages/contracts/README.md apps/api/src apps/web/src infrastructure scripts docs .gitlab-ci.yml README.md; do
  if [ -e "${p}" ]; then
    DASH_TARGETS+=("${p}")
  fi
done
if grep -rnE "${EM_DASH}|${EN_DASH}" "${DASH_TARGETS[@]}"; then
  echo "ERROR: em-dash or en-dash found"
  FAIL=1
fi

echo "=== 4. Checking compliance language ==="
COMPLIANCE_TARGETS=()
for p in packages/contracts/src packages/contracts/README.md apps/api/src apps/web/src docs README.md; do
  if [ -e "${p}" ]; then
    COMPLIANCE_TARGETS+=("${p}")
  fi
done
if grep -rniE 'risk-free|rug-proof' "${COMPLIANCE_TARGETS[@]}" | grep -viE 'never|not|no "risk-free"|no "rug-proof"'; then
  echo "ERROR: unqualified risk-free or rug-proof claim found"
  FAIL=1
fi

if [ "${FAIL}" -ne 0 ]; then
  echo "Hygiene ratchet FAILED."
  exit 1
fi

echo "Hygiene ratchet PASSED."
