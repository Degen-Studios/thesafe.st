#!/usr/bin/env bash
# scripts/deploy-mainnet.sh
# Safe-by-default mainnet deployment orchestrator for TheSafe.st v1 (Base 8453 & Robinhood 4663).
# Runs non-broadcast pre-flight checks + 2-chain CREATE2 parity simulation by default (--dry-run).
# Broadcasting requires explicit --broadcast plus a Foundry keystore (--account) or hardware signer
# (--ledger / --trezor); plaintext private keys are never accepted.
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

# Load non-secret config defaults from packages/contracts/.env without overriding caller env vars.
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
      PLATFORM_TREASURY|BOOTSTRAPPER|BASE_MAINNET_RPC_URL|ROBINHOOD_RPC_URL|BASESCAN_API_KEY)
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

FREEZE_TAG="${FREEZE_TAG:-v1.0.0-rc1}"
FOUNDRY_DEFAULT_SENDER="0x1804c8AB1F12E6bbf3894d4083f33e07309d1f38"
BASE_MAINNET_RPC_URL="${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}"
ROBINHOOD_RPC_URL="${ROBINHOOD_RPC_URL:-https://rpc.mainnet.chain.robinhood.com}"

# Conservative ETH funding floors (wei) matching MAINNET_RUNBOOK.md Section 2 (~10x simulated cost)
MIN_WEI_BASE="5000000000000000"      # 0.005 ETH
MIN_WEI_ROBINHOOD="10000000000000000" # 0.010 ETH

MODE="dry-run"
CHAIN_ARG="all"
VERIFY_SOURCES=false
ALLOW_COUNTERFACTUAL_SAFE=false
SIGNER_FLAGS=()

usage() {
  cat <<'EOF'
Usage: PLATFORM_TREASURY=0x... BOOTSTRAPPER=0x... scripts/deploy-mainnet.sh [options]

Options:
  --dry-run                    Run freeze, Safe, balance, and CREATE2 parity simulation only (default)
  --broadcast                  Broadcast live transactions (requires --account, --ledger, or --trezor)
  --chain <all|8453|4663>      Target chain(s); default 'all' enforces 8453 == 4663 CREATE2 parity
  --account <name>             Foundry encrypted keystore name (e.g. safest-deployer)
  --ledger                     Use Ledger hardware wallet signer
  --trezor                     Use Trezor hardware wallet signer
  --verify-sources             After broadcast, also run BaseScan v2 / Blockscout + Sourcify verification
  --allow-counterfactual-safe  Allow broadcast even if PLATFORM_TREASURY Safe is still counterfactual
  -h, --help                   Show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run)
      MODE="dry-run"
      shift
      ;;
    --broadcast)
      MODE="broadcast"
      shift
      ;;
    --chain)
      CHAIN_ARG="${2:-}"
      shift 2
      ;;
    --account)
      if [ -z "${2:-}" ]; then
        echo "ERROR: --account requires a Foundry keystore name" >&2
        exit 1
      fi
      SIGNER_FLAGS=(--account "$2")
      shift 2
      ;;
    --ledger)
      SIGNER_FLAGS=(--ledger)
      shift
      ;;
    --trezor)
      SIGNER_FLAGS=(--trezor)
      shift
      ;;
    --verify-sources)
      VERIFY_SOURCES=true
      shift
      ;;
    --allow-counterfactual-safe)
      ALLOW_COUNTERFACTUAL_SAFE=true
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

case "${CHAIN_ARG}" in
  all)  CHAINS=(8453 4663) ;;
  8453) CHAINS=(8453) ;;
  4663) CHAINS=(4663) ;;
  *)
    echo "ERROR: --chain must be 'all', '8453', or '4663' (got '${CHAIN_ARG}')" >&2
    exit 1
    ;;
esac

is_evm_addr() {
  printf '%s' "$1" | grep -qE '^0x[0-9a-fA-F]{40}$'
}

norm_addr() {
  printf '%s' "$1" | tr 'A-F' 'a-f'
}

rpc_for_chain() {
  case "$1" in
    8453) printf '%s\n' "${BASE_MAINNET_RPC_URL}" ;;
    4663) printf '%s\n' "${ROBINHOOD_RPC_URL}" ;;
    *)    echo "ERROR: unsupported chain '$1'" >&2; exit 1 ;;
  esac
}

min_wei_for_chain() {
  case "$1" in
    8453) printf '%s\n' "${MIN_WEI_BASE}" ;;
    4663) printf '%s\n' "${MIN_WEI_ROBINHOOD}" ;;
    *)    printf '0\n' ;;
  esac
}

chain_label() {
  case "$1" in
    8453) printf 'Base Mainnet (8453)' ;;
    4663) printf 'Robinhood Chain (4663)' ;;
    *)    printf 'Chain %s' "$1" ;;
  esac
}

# 1. Validate required environment variables & signer safety
if [ -z "${PLATFORM_TREASURY:-}" ] || ! is_evm_addr "${PLATFORM_TREASURY}"; then
  echo "ERROR: PLATFORM_TREASURY must be set to a valid 0x EVM Safe multisig address" >&2
  exit 1
fi
if [ -z "${BOOTSTRAPPER:-}" ] || ! is_evm_addr "${BOOTSTRAPPER}"; then
  echo "ERROR: BOOTSTRAPPER must be set to a valid 0x EVM deployer address" >&2
  exit 1
fi
if [ "$(norm_addr "${BOOTSTRAPPER}")" = "$(norm_addr "${FOUNDRY_DEFAULT_SENDER}")" ]; then
  echo "ERROR: BOOTSTRAPPER cannot be Foundry's default sender (${FOUNDRY_DEFAULT_SENDER})" >&2
  exit 1
fi
if [ "$(norm_addr "${PLATFORM_TREASURY}")" = "$(norm_addr "${BOOTSTRAPPER}")" ]; then
  echo "ERROR: PLATFORM_TREASURY (${PLATFORM_TREASURY}) matches BOOTSTRAPPER; mainnet treasury must be a Safe multisig, not the deployer EOA." >&2
  exit 1
fi
if [ "${MODE}" = "broadcast" ] && [ "${#SIGNER_FLAGS[@]}" -eq 0 ]; then
  echo "ERROR: --broadcast requires --account <keystore>, --ledger, or --trezor (no plaintext keys)" >&2
  exit 1
fi

echo "================================================================="
echo "  TheSafe.st v1 Mainnet Deployment Orchestrator (${MODE^^})"
echo "================================================================="
echo "Target Chains     : ${CHAINS[*]}"
echo "PLATFORM_TREASURY : ${PLATFORM_TREASURY}"
echo "BOOTSTRAPPER      : ${BOOTSTRAPPER}"
echo ""

# 2. Enforce frozen audited contract source integrity
if ! git rev-parse --verify "${FREEZE_TAG}^{commit}" >/dev/null 2>&1; then
  echo "FAIL [audit-freeze]: git tag ${FREEZE_TAG} not found" >&2
  exit 1
fi
if ! git diff --quiet "${FREEZE_TAG}..HEAD" -- packages/contracts/src/ packages/contracts/deployments/84532.json; then
  echo "FAIL [audit-freeze]: packages/contracts/src/ or 84532.json drifted from ${FREEZE_TAG}" >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- packages/contracts/src/)" ]; then
  echo "FAIL [audit-freeze]: uncommitted changes in packages/contracts/src/" >&2
  exit 1
fi
echo "OK   [audit-freeze]: zero contract drift from ${FREEZE_TAG}"

# 3. Check Safe deployment status and BOOTSTRAPPER funding on each target chain
for cid in "${CHAINS[@]}"; do
  rpc="$(rpc_for_chain "${cid}")"
  label="$(chain_label "${cid}")"
  actual_cid="$(cast chain-id --rpc-url "${rpc}")"
  if [ "${actual_cid}" != "${cid}" ]; then
    echo "FAIL [rpc-${cid}]: RPC reported chainId ${actual_cid}, expected ${cid}" >&2
    exit 1
  fi

  safe_code="$(cast code "${PLATFORM_TREASURY}" --rpc-url "${rpc}")"
  if [ "${safe_code}" = "0x" ]; then
    if [ "${MODE}" = "broadcast" ] && [ "${ALLOW_COUNTERFACTUAL_SAFE}" != true ]; then
      echo "FAIL [safe-${cid}]: ${PLATFORM_TREASURY} has no deployed code on ${label}; deploy Safe first or pass --allow-counterfactual-safe" >&2
      exit 1
    fi
    echo "WARN [safe-${cid}]: ${PLATFORM_TREASURY} is COUNTERFACTUAL on ${label} (not yet deployed)"
  else
    echo "OK   [safe-${cid}]: ${PLATFORM_TREASURY} deployed on ${label}"
  fi

  bal_wei="$(cast balance "${BOOTSTRAPPER}" --rpc-url "${rpc}")"
  bal_eth="$(cast to-unit "${bal_wei}" ether)"
  min_wei="$(min_wei_for_chain "${cid}")"
  min_eth="$(cast to-unit "${min_wei}" ether)"
  underfunded="$(python3 -c 'import sys; print("1" if int(sys.argv[1]) < int(sys.argv[2]) else "0")' "${bal_wei}" "${min_wei}")"
  if [ "${underfunded}" = "1" ]; then
    if [ "${MODE}" = "broadcast" ]; then
      echo "FAIL [balance-${cid}]: BOOTSTRAPPER has ${bal_eth} ETH on ${label} (minimum floor ${min_eth} ETH)" >&2
      exit 1
    fi
    echo "WARN [balance-${cid}]: BOOTSTRAPPER has ${bal_eth} ETH on ${label} (recommended >= ${min_eth} ETH before broadcast)"
  else
    echo "OK   [balance-${cid}]: BOOTSTRAPPER funded with ${bal_eth} ETH on ${label} (floor ${min_eth} ETH)"
  fi
done

# 4. Non-broadcast simulation and full 8-contract + salt CREATE2 parity check
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

extract_manifest_fingerprint() {
  local log_file="$1"
  {
    grep -E 'TokenDeployer:|CurveDeployer:|AdapterDeployer:|TreasuryDeployer:|GovernanceDeployer:|TokenFactory:|SiblingRegistry:|SafeSuperHook:' "${log_file}" | awk '{print $1, $NF}'
    grep -E '^\s*0x[0-9a-fA-F]{64}$' "${log_file}" | tail -n 1 | awk '{print "hookSalt:", $1}'
  }
}

echo ""
echo "=== Running Non-Broadcast CREATE2 Simulation ==="
for cid in "${CHAINS[@]}"; do
  rpc="$(rpc_for_chain "${cid}")"
  label="$(chain_label "${cid}")"
  echo "--- Simulating ${label} ---"
  (
    cd "${ROOT_DIR}/packages/contracts"
    WRITE_MANIFEST=false forge script script/DeployProtocol.s.sol:DeployProtocol \
      --rpc-url "${rpc}" \
      --sender "${BOOTSTRAPPER}" > "${TMP_DIR}/${cid}.log" 2>&1
  )
  extract_manifest_fingerprint "${TMP_DIR}/${cid}.log" > "${TMP_DIR}/${cid}.fp"
  if [ "$(wc -l < "${TMP_DIR}/${cid}.fp")" -lt 9 ]; then
    echo "FAIL [sim-${cid}]: incomplete DeployProtocol output; tail of log:" >&2
    tail -n 40 "${TMP_DIR}/${cid}.log" >&2
    exit 1
  fi
  cat "${TMP_DIR}/${cid}.fp"
done

if [ "${CHAIN_ARG}" = "all" ]; then
  if ! diff -u "${TMP_DIR}/8453.fp" "${TMP_DIR}/4663.fp"; then
    echo "FAIL [create2-parity]: predicted addresses or hookSalt diverged between Base (8453) and Robinhood (4663)" >&2
    exit 1
  fi
  echo "OK   [create2-parity]: all 8 singletons and hookSalt match byte-for-byte across Base (8453) & Robinhood (4663)"
fi

if [ "${MODE}" = "dry-run" ]; then
  echo ""
  echo "DRY-RUN COMPLETE (zero transactions broadcast)."
  echo "When audit sign-off, Safe deployment, and BOOTSTRAPPER funding are complete, run:"
  echo "  PLATFORM_TREASURY=${PLATFORM_TREASURY} BOOTSTRAPPER=${BOOTSTRAPPER} \\"
  echo "    bash scripts/deploy-mainnet.sh --broadcast --account safest-deployer --verify-sources"
  exit 0
fi

# 5. Live Broadcast (--broadcast explicit)
echo ""
echo "=== Broadcasting Audited v1 Singletons ==="
for cid in "${CHAINS[@]}"; do
  rpc="$(rpc_for_chain "${cid}")"
  label="$(chain_label "${cid}")"
  echo "--- Broadcasting to ${label} ---"
  (
    cd "${ROOT_DIR}/packages/contracts"
    WRITE_MANIFEST=true forge script script/DeployProtocol.s.sol:DeployProtocol \
      --rpc-url "${rpc}" \
      --sender "${BOOTSTRAPPER}" \
      "${SIGNER_FLAGS[@]}" \
      --broadcast \
      --slow
  )
  if [ ! -f "${ROOT_DIR}/packages/contracts/deployments/${cid}.json" ]; then
    echo "FAIL [manifest-${cid}]: expected packages/contracts/deployments/${cid}.json after broadcast" >&2
    exit 1
  fi
  echo "OK   [broadcast-${cid}]: wrote packages/contracts/deployments/${cid}.json"
done

# 6. Post-deploy on-chain assertions, parity, and optional explorer verification
VERIFY_ARGS=(--chain "${CHAIN_ARG}")
if [ "${VERIFY_SOURCES}" = true ]; then
  VERIFY_ARGS+=(--verify-sources)
fi
echo ""
bash "${ROOT_DIR}/scripts/verify-mainnet-deployment.sh" "${VERIFY_ARGS[@]}"
