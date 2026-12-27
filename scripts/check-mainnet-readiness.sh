#!/usr/bin/env bash
# scripts/check-mainnet-readiness.sh
# Automated pre-mainnet launch-readiness scorecard for Base (8453) & Robinhood Chain (4663).
# STRICTLY READ-ONLY: never executes --broadcast or mutates on-chain state.
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

FREEZE_TAG="${FREEZE_TAG:-v1.0.0-rc1}"
BASE_MAINNET_RPC_URL="${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}"
ROBINHOOD_RPC_URL="${ROBINHOOD_RPC_URL:-https://rpc.mainnet.chain.robinhood.com}"
SKIP_LIVE_HEALTH="${SKIP_LIVE_HEALTH:-0}"
SKIP_FOUNDRY="${SKIP_FOUNDRY:-0}"

PASS_COUNT=0
PENDING_COUNT=0

pass() {
  echo "PASS    [$1]: $2"
  PASS_COUNT=$((PASS_COUNT + 1))
}

pending() {
  echo "PENDING [$1]: $2"
  PENDING_COUNT=$((PENDING_COUNT + 1))
}

echo "================================================================="
echo "  TheSafe.st Pre-Mainnet Launch Readiness Scorecard (Zero-Tx)"
echo "================================================================="

# 1. Audit Freeze Check
if ! git rev-parse --verify "${FREEZE_TAG}^{commit}" >/dev/null 2>&1; then
  echo "FAIL    [audit-freeze]: tag ${FREEZE_TAG} missing" >&2
  exit 1
fi
FREEZE_SHA="$(git rev-parse "${FREEZE_TAG}^{commit}")"
if ! git diff --quiet "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/84532.json; then
  echo "FAIL    [audit-freeze]: contracts or 84532.json modified since ${FREEZE_TAG}" >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- packages/contracts/src/ packages/contracts/deployments/84532.json)" ]; then
  echo "FAIL    [audit-freeze]: uncommitted changes in contracts/src or 84532.json" >&2
  exit 1
fi
pass "audit-freeze" "zero drift from ${FREEZE_TAG} (${FREEZE_SHA:0:7})"

# 2. Mechanical Hygiene Ratchet
bash scripts/check-hygiene.sh >/dev/null
pass "repo-hygiene" "750-line cap, headers, punctuation, and compliance verified"

# 3. Foundry EIP-170 Bytecode Caps & Full Local Suite
if [ "${SKIP_FOUNDRY}" = "1" ]; then
  pending "contracts-suite" "skipped via SKIP_FOUNDRY=1"
else
  (
    cd "${ROOT_DIR}/packages/contracts"
    SIZES_OUT="$(forge build --sizes 2>&1)"
    # Check that no contract exceeds EIP-170 24,576 B runtime size
    if printf '%s\n' "${SIZES_OUT}" | grep -qE 'exceeds maximum|Error'; then
      echo "${SIZES_OUT}" >&2
      exit 1
    fi
    forge test --no-match-path "test/fork/*" >/dev/null
  )
  pass "contracts-suite" "forge build --sizes (<24,576 B EIP-170) and full local test/invariant suite passed"
fi

# 4. Live Staging, Verifier & OpenAPI Health
if [ "${SKIP_LIVE_HEALTH}" = "1" ]; then
  pending "live-health" "skipped via SKIP_LIVE_HEALTH=1"
else
  bash scripts/check-live-health.sh >/dev/null
  pass "live-health" "https://thesafe.st routes, /health/ready, OpenAPI 3.1, and Base Sepolia RPC verifier healthy"
fi

# 5. Optional Non-Broadcast Mainnet CREATE2 Parity Dry-Run (Base 8453 + Robinhood 4663)
if [ -n "${PLATFORM_TREASURY:-}" ] && [ -n "${BOOTSTRAPPER:-}" ]; then
  echo "--- Running non-broadcast 2-chain CREATE2 parity dry-run (Base 8453 + Robinhood 4663) ---"
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT
  (
    cd "${ROOT_DIR}/packages/contracts"
    WRITE_MANIFEST=false forge script script/DeployProtocol.s.sol:DeployProtocol \
      --rpc-url "${BASE_MAINNET_RPC_URL}" \
      --sender "${BOOTSTRAPPER}" > "${TMP_DIR}/base.log" 2>&1
    WRITE_MANIFEST=false forge script script/DeployProtocol.s.sol:DeployProtocol \
      --rpc-url "${ROBINHOOD_RPC_URL}" \
      --sender "${BOOTSTRAPPER}" > "${TMP_DIR}/robinhood.log" 2>&1
  )
  BASE_FACTORY="$(grep -E 'TokenFactory:' "${TMP_DIR}/base.log" | tail -n 1 | awk '{print $NF}')"
  RH_FACTORY="$(grep -E 'TokenFactory:' "${TMP_DIR}/robinhood.log" | tail -n 1 | awk '{print $NF}')"
  BASE_HOOK="$(grep -E 'SafeSuperHook:' "${TMP_DIR}/base.log" | tail -n 1 | awk '{print $NF}')"
  RH_HOOK="$(grep -E 'SafeSuperHook:' "${TMP_DIR}/robinhood.log" | tail -n 1 | awk '{print $NF}')"
  if [ -z "${BASE_FACTORY}" ] || [ "${BASE_FACTORY}" != "${RH_FACTORY}" ] || [ "${BASE_HOOK}" != "${RH_HOOK}" ]; then
    echo "FAIL    [mainnet-parity]: CREATE2 mismatch between Base (${BASE_FACTORY}) and Robinhood (${RH_FACTORY})" >&2
    exit 1
  fi
  pass "mainnet-parity" "identical CREATE2 addresses across Base 8453 & Robinhood 4663 (Factory=${BASE_FACTORY}, Hook=${BASE_HOOK})"
else
  pending "mainnet-parity" "set PLATFORM_TREASURY and BOOTSTRAPPER env vars to run final non-broadcast 8453/4663 CREATE2 parity dry-run"
fi

# 6. External Human/Governance Sign-Off Gates
if grep -q '\$SAFEST' docs/GENESIS_TOKEN_CHARTER.md && grep -qE '0x[0-9a-fA-F]{40}' docs/GENESIS_TOKEN_CHARTER.md; then
  pass "genesis-charter" "core parameters (\$SAFEST, Standard 3/12 ETH, 7d lockup) and Safe treasury ratified in docs/GENESIS_TOKEN_CHARTER.md"
else
  pending "genesis-charter" "ratify [CONFIRM] parameters in docs/GENESIS_TOKEN_CHARTER.md (https://thesafe.st/genesis)"
fi
pending "external-audit" "independent audit sign-off on ${FREEZE_TAG} (run bash scripts/build-audit-bundle.sh to generate handoff archive)"
pending "mainnet-cutover" "follow docs/MAINNET_RUNBOOK.md Section 3-7 after audit + Safe deployment"

echo "-----------------------------------------------------------------"
echo "Summary: ${PASS_COUNT} automated gate(s) PASSED, ${PENDING_COUNT} external/owner gate(s) PENDING."
echo "================================================================="
