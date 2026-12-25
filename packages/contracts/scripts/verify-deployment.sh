#!/usr/bin/env bash
# packages/contracts/scripts/verify-deployment.sh
#
# Post-deployment on-chain sanity checks and source verification for TheSafe.st v1.
#
# Usage:
#   ./packages/contracts/scripts/verify-deployment.sh <chainId> [all|etherscan|blockscout|sourcify]
#
# Environment (also loaded from packages/contracts/.env if present):
#   RPC_URL / BASE_SEPOLIA_RPC_URL / BASE_MAINNET_RPC_URL
#   BASESCAN_API_KEY or ETHERSCAN_API_KEY (required for etherscan verifier)
#   BLOCKSCOUT_URL (override default Blockscout API URL)
#   HOOK_POOL_MANAGER_OVERRIDE (defaults to zero address for live chains)

set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -f "${PKG_ROOT}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "${PKG_ROOT}/.env"
  set +a
fi

ZERO_ADDRESS="0x0000000000000000000000000000000000000000"
CHAIN_ID="${1:-}"
VERIFIER="${2:-all}"

if [[ -z "${CHAIN_ID}" || ! "${CHAIN_ID}" =~ ^[0-9]+$ ]]; then
  echo "usage: $(basename "$0") <numeric-chainId> [all|etherscan|blockscout|sourcify]" >&2
  exit 2
fi

MANIFEST="${PKG_ROOT}/deployments/${CHAIN_ID}.json"
if [[ ! -f "${MANIFEST}" ]]; then
  echo "manifest not found: ${MANIFEST}" >&2
  exit 1
fi

json_field() {
  python3 - "${MANIFEST}" "$1" <<'PY'
import json, sys

path, dotted = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as fh:
    node = json.load(fh)
for key in dotted.split("."):
    if not isinstance(node, dict) or key not in node:
        sys.stderr.write(f"missing key '{dotted}' in {path}\n")
        sys.exit(1)
    node = node[key]
print(node if isinstance(node, str) else json.dumps(node))
PY
}

TOKEN_DEPLOYER="$(json_field contracts.tokenDeployer)"
CURVE_DEPLOYER="$(json_field contracts.curveDeployer)"
ADAPTER_DEPLOYER="$(json_field contracts.adapterDeployer)"
TREASURY_DEPLOYER="$(json_field contracts.treasuryDeployer)"
GOVERNANCE_DEPLOYER="$(json_field contracts.governanceDeployer)"
TOKEN_FACTORY="$(json_field contracts.tokenFactory)"
SIBLING_REGISTRY="$(json_field contracts.siblingRegistry)"
SAFE_SUPER_HOOK="$(json_field contracts.safeSuperHook)"

PLATFORM_TREASURY="$(json_field platformTreasury)"
BOOTSTRAPPER="$(json_field bootstrapper)"
CHAIN_POOL_MANAGER="$(json_field chainConfig.poolManager)"
HOOK_POOL_MANAGER_OVERRIDE="${HOOK_POOL_MANAGER_OVERRIDE:-${ZERO_ADDRESS}}"

default_rpc() {
  case "$1" in
    8453) echo "${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}" ;;
    84532) echo "${BASE_SEPOLIA_RPC_URL:-https://sepolia.base.org}" ;;
    31337) echo "http://127.0.0.1:8545" ;;
    *) echo "" ;;
  esac
}

RPC_URL="${RPC_URL:-$(default_rpc "${CHAIN_ID}")}"
if [[ -z "${RPC_URL}" ]]; then
  echo "no default RPC for chain ${CHAIN_ID}; set RPC_URL" >&2
  exit 2
fi

echo "=== Verifying TheSafe.st v1 on chain ${CHAIN_ID} (${RPC_URL}) ==="

require_code() {
  local label="$1" addr="$2" code
  code="$(cast code "${addr}" --rpc-url "${RPC_URL}" 2>/dev/null || true)"
  if [[ -z "${code}" || "${code}" == "0x" ]]; then
    echo "FAIL: ${label} has no code at ${addr}" >&2
    exit 1
  fi
  echo "ok:   ${label} code present at ${addr}"
}

assert_addr_eq() {
  local label="$1" actual="$2" expected="$3"
  if [[ "$(echo "${actual}" | tr 'A-Z' 'a-z')" != "$(echo "${expected}" | tr 'A-Z' 'a-z')" ]]; then
    echo "FAIL: ${label} is ${actual}, expected ${expected}" >&2
    exit 1
  fi
  echo "ok:   ${label} == ${actual}"
}

require_code "TokenDeployer" "${TOKEN_DEPLOYER}"
require_code "CurveDeployer" "${CURVE_DEPLOYER}"
require_code "AdapterDeployer" "${ADAPTER_DEPLOYER}"
require_code "TreasuryDeployer" "${TREASURY_DEPLOYER}"
require_code "GovernanceDeployer" "${GOVERNANCE_DEPLOYER}"
require_code "TokenFactory" "${TOKEN_FACTORY}"
require_code "SiblingRegistry" "${SIBLING_REGISTRY}"
require_code "SafeSuperHook" "${SAFE_SUPER_HOOK}"

assert_addr_eq "TokenFactory.hook()" \
  "$(cast call "${TOKEN_FACTORY}" "hook()(address)" --rpc-url "${RPC_URL}")" \
  "${SAFE_SUPER_HOOK}"
assert_addr_eq "TokenFactory.siblingRegistry()" \
  "$(cast call "${TOKEN_FACTORY}" "siblingRegistry()(address)" --rpc-url "${RPC_URL}")" \
  "${SIBLING_REGISTRY}"
assert_addr_eq "SiblingRegistry.factory()" \
  "$(cast call "${SIBLING_REGISTRY}" "factory()(address)" --rpc-url "${RPC_URL}")" \
  "${TOKEN_FACTORY}"
assert_addr_eq "SafeSuperHook.poolManager()" \
  "$(cast call "${SAFE_SUPER_HOOK}" "poolManager()(address)" --rpc-url "${RPC_URL}")" \
  "${CHAIN_POOL_MANAGER}"

TOKEN_FACTORY_ARGS="$(cast abi-encode "constructor(address,address,address,address,address,address,address)" \
  "${PLATFORM_TREASURY}" \
  "${TOKEN_DEPLOYER}" \
  "${CURVE_DEPLOYER}" \
  "${ADAPTER_DEPLOYER}" \
  "${TREASURY_DEPLOYER}" \
  "${GOVERNANCE_DEPLOYER}" \
  "${BOOTSTRAPPER}")"
SIBLING_REGISTRY_ARGS="$(cast abi-encode "constructor(address)" "${TOKEN_FACTORY}")"
SAFE_SUPER_HOOK_ARGS="$(cast abi-encode "constructor(address,address,address)" \
  "${SIBLING_REGISTRY}" \
  "${PLATFORM_TREASURY}" \
  "${HOOK_POOL_MANAGER_OVERRIDE}")"

case "${VERIFIER}" in
  all) VERIFIERS=(etherscan blockscout sourcify) ;;
  etherscan|blockscout|sourcify) VERIFIERS=("${VERIFIER}") ;;
  *)
    echo "unknown verifier: ${VERIFIER} (expected all|etherscan|blockscout|sourcify)" >&2
    exit 2
    ;;
esac

default_blockscout() {
  case "$1" in
    8453) echo "https://base.blockscout.com/api/" ;;
    84532) echo "https://base-sepolia.blockscout.com/api/" ;;
    *) echo "" ;;
  esac
}

ETHERSCAN_KEY="${BASESCAN_API_KEY:-${ETHERSCAN_API_KEY:-}}"
BLOCKSCOUT_API="${BLOCKSCOUT_URL:-$(default_blockscout "${CHAIN_ID}")}"

cd "${PKG_ROOT}"

verify_one() {
  local contract="$1" addr="$2" ctor="$3" v
  for v in "${VERIFIERS[@]}"; do
    local -a cmd=(forge verify-contract --chain-id "${CHAIN_ID}" --watch --retries 24 --delay 5 "${addr}" "${contract}")
    if [[ -n "${ctor}" ]]; then
      cmd+=(--constructor-args "${ctor}")
    fi

    case "${v}" in
      etherscan)
        if [[ -z "${ETHERSCAN_KEY}" ]]; then
          echo "skip: etherscan (BASESCAN_API_KEY / ETHERSCAN_API_KEY not set) for ${contract}"
          continue
        fi
        cmd+=(--verifier etherscan --verifier-url "https://api.etherscan.io/v2/api?chainid=${CHAIN_ID}" --etherscan-api-key "${ETHERSCAN_KEY}")
        ;;
      blockscout)
        if [[ -z "${BLOCKSCOUT_API}" ]]; then
          echo "skip: blockscout (no URL for chain ${CHAIN_ID}) for ${contract}"
          continue
        fi
        cmd+=(--verifier blockscout --verifier-url "${BLOCKSCOUT_API}")
        ;;
      sourcify)
        cmd+=(--verifier sourcify)
        ;;
    esac

    echo "--- [${v}] ${contract} @ ${addr} ---"
    "${cmd[@]}"
  done
}

verify_one "src/core/SuiteDeployers.sol:TokenDeployer" "${TOKEN_DEPLOYER}" ""
verify_one "src/core/SuiteDeployers.sol:CurveDeployer" "${CURVE_DEPLOYER}" ""
verify_one "src/core/SuiteDeployers.sol:AdapterDeployer" "${ADAPTER_DEPLOYER}" ""
verify_one "src/core/SuiteDeployers.sol:TreasuryDeployer" "${TREASURY_DEPLOYER}" ""
verify_one "src/core/SuiteDeployers.sol:GovernanceDeployer" "${GOVERNANCE_DEPLOYER}" ""
verify_one "src/core/TokenFactory.sol:TokenFactory" "${TOKEN_FACTORY}" "${TOKEN_FACTORY_ARGS}"
verify_one "src/core/SiblingRegistry.sol:SiblingRegistry" "${SIBLING_REGISTRY}" "${SIBLING_REGISTRY_ARGS}"
verify_one "src/dex/SafeSuperHook.sol:SafeSuperHook" "${SAFE_SUPER_HOOK}" "${SAFE_SUPER_HOOK_ARGS}"

echo "=== Verification complete for chain ${CHAIN_ID} ==="
