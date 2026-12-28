#!/usr/bin/env bash
# scripts/verify-v1-1-deployment.sh
# Post-deploy on-chain invariant checker and source verifier for TheSafe.st v1.1 singletons
# (v1.1-<chainId>.json) and the $SAFEST burn-to-claim migration suite
# (safest-v1.1-migration-<chainId>.json). Never broadcasts transactions.
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_DIR="${ROOT_DIR}/packages/contracts/deployments"

DEFAULT_BASE_V1_REGISTRY="0x936EF18c1B983689503d39d009CBD50F2b040c8a"
ZERO_ADDR="0x0000000000000000000000000000000000000000"
MAX_SUPPLY_WEI="1000000000000000000000000000"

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
      BASE_MAINNET_RPC_URL|ROBINHOOD_RPC_URL|BASE_SEPOLIA_RPC_URL|BASESCAN_API_KEY|V1_SIBLING_REGISTRY)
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

CHAIN_ID="8453"
VERIFY_SOURCES=false
SKIP_MIGRATION=false
DRY_RUN=false
MANIFEST_OVERRIDE=""
MIGRATION_MANIFEST_OVERRIDE=""
V1_REGISTRY_ARG="${V1_SIBLING_REGISTRY:-}"

usage() {
  cat <<'EOF'
Usage: scripts/verify-v1-1-deployment.sh [options]
  --chain <8453|4663|84532>         Target chain ID (default: 8453)
  --check-only                      Run on-chain cast call assertions only (default)
  --verify-sources                  Also run forge verify-contract (BaseScan v2 / Blockscout + Sourcify)
  --skip-migration                  Skip migration suite verification even if manifest is present
  --manifest <path>                 Custom path to v1.1-<chainId>.json manifest
  --migration-manifest <path>       Custom path to safest-v1.1-migration-<chainId>.json manifest
  --v1-sibling-registry <address>   Override v1 SiblingRegistry constructor arg for TokenFactory
  --dry-run                         Print cast and forge verify commands without hitting RPC or explorers
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --chain)
      CHAIN_ID="${2:-}"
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
    --skip-migration)
      SKIP_MIGRATION=true
      shift
      ;;
    --manifest)
      MANIFEST_OVERRIDE="${2:-}"
      shift 2
      ;;
    --migration-manifest)
      MIGRATION_MANIFEST_OVERRIDE="${2:-}"
      shift 2
      ;;
    --v1-sibling-registry)
      V1_REGISTRY_ARG="${2:-}"
      shift 2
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

norm_str() {
  printf '%s' "$1" | tr 'A-F' 'a-f'
}

strip_cast_uint() {
  # Foundry prints large uint256 values as "<dec> [<sci>]"; keep only the integer token.
  printf '%s' "${1%% *}"
}

assert_eq_addr() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [ "$(norm_str "${actual}")" != "$(norm_str "${expected}")" ]; then
    echo "FAIL [${label}]: got ${actual}, expected ${expected}" >&2
    exit 1
  fi
  echo "OK   [${label}]: ${actual}"
}

assert_eq_uint() {
  local label="$1"
  local actual expected
  actual="$(strip_cast_uint "$2")"
  expected="$(strip_cast_uint "$3")"
  if [ "${actual}" != "${expected}" ]; then
    echo "FAIL [${label}]: got ${actual}, expected ${expected}" >&2
    exit 1
  fi
  echo "OK   [${label}]: ${actual}"
}

assert_true() {
  local label="$1"
  local actual="$2"
  if [ "$(norm_str "${actual}")" != "true" ]; then
    echo "FAIL [${label}]: got ${actual}, expected true" >&2
    exit 1
  fi
  echo "OK   [${label}]: true"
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

resolve_v1_registry_default() {
  if [ -n "${V1_REGISTRY_ARG}" ]; then
    printf '%s\n' "${V1_REGISTRY_ARG}"
    return 0
  fi
  local v1_manifest="${DEPLOY_DIR}/${CHAIN_ID}.json"
  if [ -f "${v1_manifest}" ]; then
    local from_manifest
    from_manifest="$(jq -r '.contracts.siblingRegistry // empty' "${v1_manifest}")"
    if [ -n "${from_manifest}" ]; then
      printf '%s\n' "${from_manifest}"
      return 0
    fi
  fi
  if [ "${CHAIN_ID}" = "8453" ]; then
    printf '%s\n' "${DEFAULT_BASE_V1_REGISTRY}"
    return 0
  fi
  printf '%s\n' "${ZERO_ADDR}"
}

build_verifier_flags() {
  VERIFIER_FLAGS=()
  if [ "${CHAIN_ID}" = "4663" ]; then
    VERIFIER_FLAGS=(--verifier blockscout --verifier-url "https://robinhoodchain.blockscout.com/api/")
    return 0
  fi
  if [ -z "${BASESCAN_API_KEY:-}" ] && [ "${DRY_RUN}" != true ]; then
    echo "ERROR: set BASESCAN_API_KEY to verify chain ${CHAIN_ID} on BaseScan v2" >&2
    exit 1
  fi
  if [ "${DRY_RUN}" = true ]; then
    VERIFIER_FLAGS=(--etherscan-api-key "<BASESCAN_API_KEY>")
  else
    VERIFIER_FLAGS=(--etherscan-api-key "${BASESCAN_API_KEY}")
  fi
}

verify_contract_dual() {
  local addr="$1"
  local contract="$2"
  local ctor_args="${3:-}"
  if [ -n "${ctor_args}" ]; then
    run_cmd forge verify-contract --chain-id "${CHAIN_ID}" --watch "${addr}" "${contract}" \
      --constructor-args "${ctor_args}" "${VERIFIER_FLAGS[@]}"
    run_cmd forge verify-contract --chain-id "${CHAIN_ID}" --verifier sourcify "${addr}" "${contract}" \
      --constructor-args "${ctor_args}"
  else
    run_cmd forge verify-contract --chain-id "${CHAIN_ID}" --watch "${addr}" "${contract}" \
      "${VERIFIER_FLAGS[@]}"
    run_cmd forge verify-contract --chain-id "${CHAIN_ID}" --verifier sourcify "${addr}" "${contract}"
  fi
}

check_protocol_onchain() {
  local manifest="$1"
  local rpc factory registry hook treasury migration_deployer expected_v1_reg
  rpc="$(rpc_for_chain "${CHAIN_ID}")"
  factory="$(jq -r '.contracts.tokenFactory' "${manifest}")"
  registry="$(jq -r '.contracts.siblingRegistry' "${manifest}")"
  hook="$(jq -r '.contracts.safeSuperHook' "${manifest}")"
  treasury="$(jq -r '.platformTreasury' "${manifest}")"
  migration_deployer="$(jq -r '.contracts.migrationDeployer' "${manifest}")"
  expected_v1_reg="$(resolve_v1_registry_default)"

  echo "=== On-Chain Assertions: v1.1 Protocol Singletons (Chain ${CHAIN_ID}) ==="
  if [ "${DRY_RUN}" = true ]; then
    run_cmd cast call "${factory}" "hook()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${factory}" "siblingRegistry()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${factory}" "platformTreasury()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${factory}" "migrationDeployer()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${factory}" "v1SiblingRegistry()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${registry}" "factory()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${hook}" "siblingRegistry()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${hook}" "platformTreasury()(address)" --rpc-url "${rpc}"
    RESOLVED_V1_REGISTRY="${expected_v1_reg}"
    return 0
  fi

  local got_hook got_reg got_treasury got_mig_dep got_v1_reg got_factory got_hook_reg got_hook_treasury
  got_hook="$(cast call "${factory}" "hook()(address)" --rpc-url "${rpc}")"
  got_reg="$(cast call "${factory}" "siblingRegistry()(address)" --rpc-url "${rpc}")"
  got_treasury="$(cast call "${factory}" "platformTreasury()(address)" --rpc-url "${rpc}")"
  got_mig_dep="$(cast call "${factory}" "migrationDeployer()(address)" --rpc-url "${rpc}")"
  got_v1_reg="$(cast call "${factory}" "v1SiblingRegistry()(address)" --rpc-url "${rpc}")"
  got_factory="$(cast call "${registry}" "factory()(address)" --rpc-url "${rpc}")"
  got_hook_reg="$(cast call "${hook}" "siblingRegistry()(address)" --rpc-url "${rpc}")"
  got_hook_treasury="$(cast call "${hook}" "platformTreasury()(address)" --rpc-url "${rpc}")"

  assert_eq_addr "v1.1-${CHAIN_ID}:TokenFactory.hook" "${got_hook}" "${hook}"
  assert_eq_addr "v1.1-${CHAIN_ID}:TokenFactory.siblingRegistry" "${got_reg}" "${registry}"
  assert_eq_addr "v1.1-${CHAIN_ID}:TokenFactory.platformTreasury" "${got_treasury}" "${treasury}"
  assert_eq_addr "v1.1-${CHAIN_ID}:TokenFactory.migrationDeployer" "${got_mig_dep}" "${migration_deployer}"
  if [ "$(norm_str "${expected_v1_reg}")" != "$(norm_str "${ZERO_ADDR}")" ]; then
    assert_eq_addr "v1.1-${CHAIN_ID}:TokenFactory.v1SiblingRegistry" "${got_v1_reg}" "${expected_v1_reg}"
  else
    echo "OK   [v1.1-${CHAIN_ID}:TokenFactory.v1SiblingRegistry]: ${got_v1_reg}"
  fi
  assert_eq_addr "v1.1-${CHAIN_ID}:SiblingRegistry.factory" "${got_factory}" "${factory}"
  assert_eq_addr "v1.1-${CHAIN_ID}:SafeSuperHook.siblingRegistry" "${got_hook_reg}" "${registry}"
  assert_eq_addr "v1.1-${CHAIN_ID}:SafeSuperHook.platformTreasury" "${got_hook_treasury}" "${treasury}"
  RESOLVED_V1_REGISTRY="${got_v1_reg}"
}

verify_protocol_sources() {
  local manifest="$1"
  local factory registry hook treasury bootstrapper v1_reg
  factory="$(jq -r '.contracts.tokenFactory' "${manifest}")"
  registry="$(jq -r '.contracts.siblingRegistry' "${manifest}")"
  hook="$(jq -r '.contracts.safeSuperHook' "${manifest}")"
  treasury="$(jq -r '.platformTreasury' "${manifest}")"
  bootstrapper="$(jq -r '.bootstrapper' "${manifest}")"
  v1_reg="${RESOLVED_V1_REGISTRY:-$(resolve_v1_registry_default)}"

  local factory_args hook_args
  factory_args="$(cast abi-encode "constructor(address,address,address,address,address,address,address,address,address)" \
    "${treasury}" \
    "$(jq -r '.contracts.tokenDeployer' "${manifest}")" \
    "$(jq -r '.contracts.curveDeployer' "${manifest}")" \
    "$(jq -r '.contracts.adapterDeployer' "${manifest}")" \
    "$(jq -r '.contracts.treasuryDeployer' "${manifest}")" \
    "$(jq -r '.contracts.governanceDeployer' "${manifest}")" \
    "$(jq -r '.contracts.migrationDeployer' "${manifest}")" \
    "${v1_reg}" \
    "${bootstrapper}")"
  hook_args="$(cast abi-encode "constructor(address,address,address)" \
    "${registry}" "${treasury}" "${ZERO_ADDR}")"

  echo "=== Source Verification: v1.1 Protocol Singletons (Chain ${CHAIN_ID}) ==="
  (
    cd "${ROOT_DIR}/packages/contracts"
    for spec in \
      "tokenDeployer:src/core/SuiteDeployers.sol:TokenDeployer" \
      "curveDeployer:src/core/SuiteDeployers.sol:CurveDeployer" \
      "adapterDeployer:src/core/SuiteDeployers.sol:AdapterDeployer" \
      "treasuryDeployer:src/core/SuiteDeployers.sol:TreasuryDeployer" \
      "governanceDeployer:src/core/SuiteDeployers.sol:GovernanceDeployer" \
      "migrationDeployer:src/core/SuiteDeployers.sol:MigrationDeployer"; do
      local key="${spec%%:*}"
      local contract="${spec#*:}"
      local addr
      addr="$(jq -r ".contracts.${key}" "${manifest}")"
      verify_contract_dual "${addr}" "${contract}"
    done

    verify_contract_dual "${factory}" "src/core/TokenFactory.sol:TokenFactory" "${factory_args}"
    # v1.1 SiblingRegistry uses a zero-arg constructor (factory = msg.sender).
    verify_contract_dual "${registry}" "src/core/SiblingRegistry.sol:SiblingRegistry"
    verify_contract_dual "${hook}" "src/dex/SafeSuperHook.sol:SafeSuperHook" "${hook_args}"
  )
}

check_migration_onchain() {
  local protocol_manifest="$1"
  local mig_manifest="$2"
  local rpc registry vault v1_token v11_token v11_curve cutoff alloc
  rpc="$(rpc_for_chain "${CHAIN_ID}")"
  registry="$(jq -r '.contracts.siblingRegistry' "${protocol_manifest}")"
  vault="$(jq -r '.migrationVault' "${mig_manifest}")"
  v1_token="$(jq -r '.v1Token' "${mig_manifest}")"
  v11_token="$(jq -r '.v11Token' "${mig_manifest}")"
  v11_curve="$(jq -r '.v11Curve' "${mig_manifest}")"
  cutoff="$(jq -r '.cutoffTimestamp' "${mig_manifest}")"
  alloc="$(jq -r '.initialAllocation' "${mig_manifest}")"

  echo "=== On-Chain Assertions: \$SAFEST v1.1 Migration Suite (Chain ${CHAIN_ID}) ==="
  if [ "${DRY_RUN}" = true ]; then
    run_cmd cast call "${vault}" "v1Token()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${vault}" "v11Token()(address)" --rpc-url "${rpc}"
    run_cmd cast call "${vault}" "cutoffTimestamp()(uint256)" --rpc-url "${rpc}"
    run_cmd cast call "${vault}" "initialAllocation()(uint256)" --rpc-url "${rpc}"
    run_cmd cast call "${vault}" "vaultBalance()(uint256)" --rpc-url "${rpc}"
    run_cmd cast call "${vault}" "totalMigrated()(uint256)" --rpc-url "${rpc}"
    run_cmd cast call "${registry}" "isCurveForToken(address,address)(bool)" "${v11_curve}" "${v11_token}" --rpc-url "${rpc}"
    run_cmd cast call "${v11_token}" "totalSupply()(uint256)" --rpc-url "${rpc}"
    return 0
  fi

  local got_v1 got_v11 got_cutoff got_alloc got_vbal got_migrated got_registered got_supply
  got_v1="$(cast call "${vault}" "v1Token()(address)" --rpc-url "${rpc}")"
  got_v11="$(cast call "${vault}" "v11Token()(address)" --rpc-url "${rpc}")"
  got_cutoff="$(cast call "${vault}" "cutoffTimestamp()(uint256)" --rpc-url "${rpc}")"
  got_alloc="$(cast call "${vault}" "initialAllocation()(uint256)" --rpc-url "${rpc}")"
  got_vbal="$(strip_cast_uint "$(cast call "${vault}" "vaultBalance()(uint256)" --rpc-url "${rpc}")")"
  got_migrated="$(strip_cast_uint "$(cast call "${vault}" "totalMigrated()(uint256)" --rpc-url "${rpc}")")"
  got_registered="$(cast call "${registry}" "isCurveForToken(address,address)(bool)" "${v11_curve}" "${v11_token}" --rpc-url "${rpc}")"
  got_supply="$(strip_cast_uint "$(cast call "${v11_token}" "totalSupply()(uint256)" --rpc-url "${rpc}")")"

  assert_eq_addr "migration-${CHAIN_ID}:BurnToClaimMigration.v1Token" "${got_v1}" "${v1_token}"
  assert_eq_addr "migration-${CHAIN_ID}:BurnToClaimMigration.v11Token" "${got_v11}" "${v11_token}"
  assert_eq_uint "migration-${CHAIN_ID}:BurnToClaimMigration.cutoffTimestamp" "${got_cutoff}" "${cutoff}"
  assert_eq_uint "migration-${CHAIN_ID}:BurnToClaimMigration.initialAllocation" "${got_alloc}" "${alloc}"
  assert_true "migration-${CHAIN_ID}:SiblingRegistry.isCurveForToken" "${got_registered}"

  python3 - "${got_vbal}" "${got_migrated}" "${alloc}" "${got_supply}" "${MAX_SUPPLY_WEI}" "${CHAIN_ID}" <<'PY'
import sys
vbal, migrated, alloc, supply, max_supply, cid = [int(x) for x in sys.argv[1:6]] + [sys.argv[6]]
if vbal + migrated < alloc:
    sys.stderr.write(f"FAIL [migration-{cid}:reserve-accounting]: vaultBalance({vbal}) + totalMigrated({migrated}) < initialAllocation({alloc})\n")
    sys.exit(1)
print(f"OK   [migration-{cid}:reserve-accounting]: vaultBalance={vbal} totalMigrated={migrated} initialAllocation={alloc}")
if supply <= 0 or supply > max_supply:
    sys.stderr.write(f"FAIL [migration-{cid}:v11Token.totalSupply]: {supply} outside (0, {max_supply}]\n")
    sys.exit(1)
print(f"OK   [migration-{cid}:v11Token.totalSupply]: {supply}")
PY
}

verify_migration_sources() {
  local mig_manifest="$1"
  local vault v1_token v11_token cutoff alloc vault_args
  vault="$(jq -r '.migrationVault' "${mig_manifest}")"
  v1_token="$(jq -r '.v1Token' "${mig_manifest}")"
  v11_token="$(jq -r '.v11Token' "${mig_manifest}")"
  cutoff="$(jq -r '.cutoffTimestamp' "${mig_manifest}")"
  alloc="$(jq -r '.initialAllocation' "${mig_manifest}")"

  vault_args="$(cast abi-encode "constructor(address,address,uint256,uint256)" \
    "${v1_token}" "${v11_token}" "${cutoff}" "${alloc}")"

  echo "=== Source Verification: \$SAFEST v1.1 Migration Suite (Chain ${CHAIN_ID}) ==="
  (
    cd "${ROOT_DIR}/packages/contracts"
    verify_contract_dual "${vault}" "src/core/BurnToClaimMigration.sol:BurnToClaimMigration" "${vault_args}"

    # All 7 child suite contracts read deploy parameters from transient storage (zero-arg constructors).
    for spec in \
      "v11Token:src/core/SafeSuperToken.sol:SafeSuperToken" \
      "v11Curve:src/core/BondingCurve.sol:BondingCurve" \
      "lpAdapter:src/dex/UniswapV4Adapter.sol:UniswapV4Adapter" \
      "feeDisbursement:src/treasury/FeeDisbursementContract.sol:FeeDisbursementContract" \
      "treasury:src/treasury/AutonomousTreasury.sol:AutonomousTreasury" \
      "boostVault:src/treasury/BoostVault.sol:BoostVault" \
      "governor:src/governance/CTOGovernor.sol:CTOGovernor"; do
      local key="${spec%%:*}"
      local contract="${spec#*:}"
      local addr
      addr="$(jq -r ".${key}" "${mig_manifest}")"
      verify_contract_dual "${addr}" "${contract}"
    done
  )
}

PROTOCOL_MANIFEST="${MANIFEST_OVERRIDE:-${DEPLOY_DIR}/v1.1-${CHAIN_ID}.json}"
if [ ! -f "${PROTOCOL_MANIFEST}" ]; then
  echo "ERROR: missing v1.1 deployment manifest ${PROTOCOL_MANIFEST}" >&2
  exit 1
fi

MIGRATION_MANIFEST="${MIGRATION_MANIFEST_OVERRIDE:-${DEPLOY_DIR}/safest-v1.1-migration-${CHAIN_ID}.json}"
RUN_MIGRATION=false
if [ "${SKIP_MIGRATION}" != true ]; then
  if [ -n "${MIGRATION_MANIFEST_OVERRIDE}" ]; then
    if [ ! -f "${MIGRATION_MANIFEST}" ]; then
      echo "ERROR: missing migration manifest ${MIGRATION_MANIFEST}" >&2
      exit 1
    fi
    RUN_MIGRATION=true
  elif [ -f "${MIGRATION_MANIFEST}" ]; then
    RUN_MIGRATION=true
  else
    echo "INFO: migration manifest ${MIGRATION_MANIFEST} not present yet; verifying v1.1 singletons only."
  fi
fi

RESOLVED_V1_REGISTRY=""
check_protocol_onchain "${PROTOCOL_MANIFEST}"
if [ "${RUN_MIGRATION}" = true ]; then
  check_migration_onchain "${PROTOCOL_MANIFEST}" "${MIGRATION_MANIFEST}"
fi

if [ "${VERIFY_SOURCES}" = true ]; then
  build_verifier_flags
  verify_protocol_sources "${PROTOCOL_MANIFEST}"
  if [ "${RUN_MIGRATION}" = true ]; then
    verify_migration_sources "${MIGRATION_MANIFEST}"
  fi
fi

echo "All v1.1 post-deploy verification checks PASSED."
