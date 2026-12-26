#!/usr/bin/env bash
# scripts/verify-mainnet-deployment.sh
# Post-deploy on-chain invariant checker and source verifier for TheSafe.st v1 singletons.
# Automates Sections 4 and 5 of docs/MAINNET_RUNBOOK.md for Base (8453), Robinhood (4663),
# and Base Sepolia (84532). Never broadcasts transactions.
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/packages/contracts/deployments"

# Load RPC and explorer key defaults from packages/contracts/.env without overriding caller env vars.
load_contracts_env_defaults() {
  local env_file="${ROOT_DIR}/packages/contracts/.env"
  [ -f "${env_file}" ] || return 0
  local line key val
  while IFS= read -r line || [ -n "${line}" ]; do
    case "${line}" in
      ''|'#'*) continue ;;
    esac
    key="$(printf '%s' "${line%%=*}" | tr -d '[:space:]')"
    val="${line#*=}"
    case "${key}" in
      BASE_MAINNET_RPC_URL|ROBINHOOD_RPC_URL|BASE_SEPOLIA_RPC_URL|BASESCAN_API_KEY)
        if [ -z "${!key:-}" ]; then
          val="${val%\"}"; val="${val#\"}"
          val="${val%\'}"; val="${val#\'}"
          export "${key}=${val}"
        fi
        ;;
    esac
  done < "${env_file}"
}
load_contracts_env_defaults

CHAIN_ARG="all"
VERIFY_SOURCES=false
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: scripts/verify-mainnet-deployment.sh [options]
  --chain <8453|4663|84532|all>  Target chain(s); default 'all' checks 8453 + 4663 and parity
  --check-only                   Run on-chain cast call assertions and cross-chain parity only (default)
  --verify-sources               Also run forge verify-contract (BaseScan v2 / Blockscout + Sourcify)
  --dry-run                      Print verification commands without executing them
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --chain)
      CHAIN_ARG="${2:-}"
      shift 2
      ;;
    --check-only)
      VERIFY_SOURCES=false
      shift
      ;;
    --verify-sources)
      VERIFY_SOURCES=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

rpc_for_chain() {
  case "$1" in
    8453)  printf '%s\n' "${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}" ;;
    4663)  printf '%s\n' "${ROBINHOOD_RPC_URL:-https://rpc.mainnet.chain.robinhood.com}" ;;
    84532) printf '%s\n' "${BASE_SEPOLIA_RPC_URL:-https://sepolia.base.org}" ;;
    *)     echo "ERROR: unsupported chain id '$1'" >&2; exit 1 ;;
  esac
}

norm_addr() {
  printf '%s' "$1" | tr 'A-F' 'a-f'
}

assert_eq_addr() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [ "$(norm_addr "${actual}")" != "$(norm_addr "${expected}")" ]; then
    echo "FAIL [${label}]: got ${actual}, expected ${expected}" >&2
    exit 1
  fi
  echo "OK   [${label}]: ${actual}"
}

run_cmd() {
  if [ "${DRY_RUN}" = true ]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

check_chain_onchain() {
  local cid="$1"
  local manifest="${DEPLOY_DIR}/${cid}.json"
  if [ ! -f "${manifest}" ]; then
    echo "ERROR: missing deployment manifest ${manifest}" >&2
    exit 1
  fi

  local rpc factory registry hook treasury
  rpc="$(rpc_for_chain "${cid}")"
  factory="$(jq -r '.contracts.tokenFactory' "${manifest}")"
  registry="$(jq -r '.contracts.siblingRegistry' "${manifest}")"
  hook="$(jq -r '.contracts.safeSuperHook' "${manifest}")"
  treasury="$(jq -r '.platformTreasury' "${manifest}")"

  echo "=== On-Chain Assertions: Chain ${cid} ==="
  local got_hook got_reg got_treasury got_factory got_hook_reg
  got_hook="$(cast call "${factory}" "hook()(address)" --rpc-url "${rpc}")"
  got_reg="$(cast call "${factory}" "siblingRegistry()(address)" --rpc-url "${rpc}")"
  got_treasury="$(cast call "${factory}" "platformTreasury()(address)" --rpc-url "${rpc}")"
  got_factory="$(cast call "${registry}" "factory()(address)" --rpc-url "${rpc}")"
  got_hook_reg="$(cast call "${hook}" "siblingRegistry()(address)" --rpc-url "${rpc}")"

  assert_eq_addr "chain-${cid}:TokenFactory.hook" "${got_hook}" "${hook}"
  assert_eq_addr "chain-${cid}:TokenFactory.siblingRegistry" "${got_reg}" "${registry}"
  assert_eq_addr "chain-${cid}:TokenFactory.platformTreasury" "${got_treasury}" "${treasury}"
  assert_eq_addr "chain-${cid}:SiblingRegistry.factory" "${got_factory}" "${factory}"
  assert_eq_addr "chain-${cid}:SafeSuperHook.siblingRegistry" "${got_hook_reg}" "${registry}"
}

check_mainnet_parity() {
  local m8453="${DEPLOY_DIR}/8453.json"
  local m4663="${DEPLOY_DIR}/4663.json"
  echo "=== Cross-Chain CREATE2 Parity (Base 8453 == Robinhood 4663) ==="
  local c8453 c4663 s8453 s4663
  c8453="$(jq -S '.contracts' "${m8453}")"
  c4663="$(jq -S '.contracts' "${m4663}")"
  s8453="$(jq -S '.salts' "${m8453}")"
  s4663="$(jq -S '.salts' "${m4663}")"
  if [ "${c8453}" != "${c4663}" ]; then
    echo "FAIL [parity]: contract addresses differ between 8453.json and 4663.json" >&2
    exit 1
  fi
  if [ "${s8453}" != "${s4663}" ]; then
    echo "FAIL [parity]: CREATE2 salts differ between 8453.json and 4663.json" >&2
    exit 1
  fi
  echo "OK   [parity]: all 8 singleton addresses and salts match byte-for-byte across 8453 and 4663"
}

verify_chain_sources() {
  local cid="$1"
  local manifest="${DEPLOY_DIR}/${cid}.json"
  local factory registry hook treasury bootstrapper
  factory="$(jq -r '.contracts.tokenFactory' "${manifest}")"
  registry="$(jq -r '.contracts.siblingRegistry' "${manifest}")"
  hook="$(jq -r '.contracts.safeSuperHook' "${manifest}")"
  treasury="$(jq -r '.platformTreasury' "${manifest}")"
  bootstrapper="$(jq -r '.bootstrapper' "${manifest}")"

  local verifier_flags=()
  if [ "${cid}" = "4663" ]; then
    verifier_flags=(--verifier blockscout --verifier-url "https://robinhoodchain.blockscout.com/api/")
  else
    if [ -z "${BASESCAN_API_KEY:-}" ] && [ "${DRY_RUN}" != true ]; then
      echo "ERROR: set BASESCAN_API_KEY to verify chain ${cid} on BaseScan v2" >&2
      exit 1
    fi
    if [ "${DRY_RUN}" = true ]; then
      verifier_flags=(--etherscan-api-key "<BASESCAN_API_KEY>")
    else
      verifier_flags=(--etherscan-api-key "${BASESCAN_API_KEY}")
    fi
  fi

  local factory_args registry_args hook_args
  factory_args="$(cast abi-encode "constructor(address,address,address,address,address,address,address)" \
    "${treasury}" \
    "$(jq -r '.contracts.tokenDeployer' "${manifest}")" \
    "$(jq -r '.contracts.curveDeployer' "${manifest}")" \
    "$(jq -r '.contracts.adapterDeployer' "${manifest}")" \
    "$(jq -r '.contracts.treasuryDeployer' "${manifest}")" \
    "$(jq -r '.contracts.governanceDeployer' "${manifest}")" \
    "${bootstrapper}")"
  registry_args="$(cast abi-encode "constructor(address)" "${factory}")"
  hook_args="$(cast abi-encode "constructor(address,address,address)" \
    "${registry}" "${treasury}" "0x0000000000000000000000000000000000000000")"

  echo "=== Source Verification: Chain ${cid} ==="
  (
    cd "${ROOT_DIR}/packages/contracts"
    for spec in \
      "tokenDeployer:src/core/SuiteDeployers.sol:TokenDeployer" \
      "curveDeployer:src/core/SuiteDeployers.sol:CurveDeployer" \
      "adapterDeployer:src/core/SuiteDeployers.sol:AdapterDeployer" \
      "treasuryDeployer:src/core/SuiteDeployers.sol:TreasuryDeployer" \
      "governanceDeployer:src/core/SuiteDeployers.sol:GovernanceDeployer"; do
      local key="${spec%%:*}"
      local contract="${spec#*:}"
      local addr
      addr="$(jq -r ".contracts.${key}" "${manifest}")"
      run_cmd forge verify-contract --chain-id "${cid}" --watch "${addr}" "${contract}" "${verifier_flags[@]}"
      run_cmd forge verify-contract --chain-id "${cid}" --verifier sourcify "${addr}" "${contract}"
    done

    run_cmd forge verify-contract --chain-id "${cid}" --watch "${factory}" \
      src/core/TokenFactory.sol:TokenFactory --constructor-args "${factory_args}" "${verifier_flags[@]}"
    run_cmd forge verify-contract --chain-id "${cid}" --verifier sourcify "${factory}" \
      src/core/TokenFactory.sol:TokenFactory --constructor-args "${factory_args}"

    run_cmd forge verify-contract --chain-id "${cid}" --watch "${registry}" \
      src/core/SiblingRegistry.sol:SiblingRegistry --constructor-args "${registry_args}" "${verifier_flags[@]}"
    run_cmd forge verify-contract --chain-id "${cid}" --verifier sourcify "${registry}" \
      src/core/SiblingRegistry.sol:SiblingRegistry --constructor-args "${registry_args}"

    run_cmd forge verify-contract --chain-id "${cid}" --watch "${hook}" \
      src/dex/SafeSuperHook.sol:SafeSuperHook --constructor-args "${hook_args}" "${verifier_flags[@]}"
    run_cmd forge verify-contract --chain-id "${cid}" --verifier sourcify "${hook}" \
      src/dex/SafeSuperHook.sol:SafeSuperHook --constructor-args "${hook_args}"
  )
}

if [ "${CHAIN_ARG}" = "all" ]; then
  CHAINS=(8453 4663)
else
  CHAINS=("${CHAIN_ARG}")
fi

for cid in "${CHAINS[@]}"; do
  check_chain_onchain "${cid}"
  if [ "${VERIFY_SOURCES}" = true ]; then
    verify_chain_sources "${cid}"
  fi
done

if [ "${CHAIN_ARG}" = "all" ]; then
  check_mainnet_parity
fi

echo "All post-deploy verification checks PASSED."
