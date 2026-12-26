#!/usr/bin/env bash
# scripts/predict-treasury-safe.sh
# Read-only Safe v1.4.1 deterministic address predictor across Base (8453) & Robinhood Chain (4663).
# Computes exact SafeProxyFactory.createProxyWithNonce CREATE2 address (verified via eth_call when
# counterfactual, or exact CREATE2 formula via proxyCreationCode() if already deployed).
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"

SAFE_L2_V141="0x29fcB43b46531BcA003ddC8FCB67FFE91900C762"
SAFE_PROXY_FACTORY_V141="0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67"
SAFE_FALLBACK_V141="0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99"
ZERO_ADDR="0x0000000000000000000000000000000000000000"

BASE_MAINNET_RPC_URL="${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}"
ROBINHOOD_RPC_URL="${ROBINHOOD_RPC_URL:-https://rpc.mainnet.chain.robinhood.com}"

OWNERS_CSV="${1:-${SAFE_OWNERS:-}}"
THRESHOLD="${2:-${SAFE_THRESHOLD:-2}}"
SALT_NONCE="${3:-${SAFE_SALT_NONCE:-8453466301}}"

if [ -z "${OWNERS_CSV}" ]; then
  echo "Usage: $0 <owner1,owner2,...> [threshold=2] [saltNonce=8453466301]" >&2
  echo "Or set SAFE_OWNERS, SAFE_THRESHOLD, SAFE_SALT_NONCE in environment." >&2
  exit 1
fi

IFS=',' read -r -a OWNER_ARR <<< "${OWNERS_CSV}"
if [ "${#OWNER_ARR[@]}" -lt "${THRESHOLD}" ] || [ "${THRESHOLD}" -lt 1 ]; then
  echo "ERROR: threshold (${THRESHOLD}) must be between 1 and owner count (${#OWNER_ARR[@]})" >&2
  exit 1
fi

OWNERS_LITERAL="["
for idx in "${!OWNER_ARR[@]}"; do
  trimmed="$(printf '%s' "${OWNER_ARR[$idx]}" | tr -d '[:space:]')"
  if ! printf '%s' "${trimmed}" | grep -qE '^0x[0-9a-fA-F]{40}$'; then
    echo "ERROR: invalid EVM owner address: '${trimmed}'" >&2
    exit 1
  fi
  if [ "${idx}" -gt 0 ]; then
    OWNERS_LITERAL="${OWNERS_LITERAL},"
  fi
  OWNERS_LITERAL="${OWNERS_LITERAL}${trimmed}"
done
OWNERS_LITERAL="${OWNERS_LITERAL}]"

INIT_DATA="$(cast calldata \
  "setup(address[],uint256,address,bytes,address,address,uint256,address)" \
  "${OWNERS_LITERAL}" \
  "${THRESHOLD}" \
  "${ZERO_ADDR}" \
  "0x" \
  "${SAFE_FALLBACK_V141}" \
  "${ZERO_ADDR}" \
  0 \
  "${ZERO_ADDR}")"

predict_on_rpc() {
  local rpc="$1"
  local sim_addr
  if sim_addr="$(cast call "${SAFE_PROXY_FACTORY_V141}" \
    "createProxyWithNonce(address,bytes,uint256)(address)" \
    "${SAFE_L2_V141}" "${INIT_DATA}" "${SALT_NONCE}" \
    --rpc-url "${rpc}" 2>/dev/null)"; then
    printf '%s\n' "${sim_addr}"
    return 0
  fi

  # Fallback if proxy is already deployed (createProxyWithNonce reverts on existing address):
  # salt = keccak256(abi.encodePacked(keccak256(initializer), saltNonce))
  # initCode = abi.encodePacked(proxyCreationCode(), uint256(uint160(singleton)))
  local creation_code init_hash salt_encoded salt init_code_hash
  creation_code="$(cast call "${SAFE_PROXY_FACTORY_V141}" "proxyCreationCode()(bytes)" --rpc-url "${rpc}")"
  init_hash="$(cast keccak "${INIT_DATA}")"
  salt_encoded="$(cast abi-encode "f(bytes32,uint256)" "${init_hash}" "${SALT_NONCE}")"
  salt="$(cast keccak "${salt_encoded}")"
  local padded_singleton
  padded_singleton="$(cast abi-encode "f(address)" "${SAFE_L2_V141}")"
  init_code_hash="$(cast keccak "${creation_code}${padded_singleton#0x}")"
  cast compute-address --salt "${salt}" --init-code-hash "${init_code_hash}" "${SAFE_PROXY_FACTORY_V141}" | awk '{print $NF}'
}

echo "=== Predicting Deterministic Safe v1.4.1 (Base 8453 & Robinhood 4663) ==="
echo "SafeL2 Singleton : ${SAFE_L2_V141}"
echo "SafeProxyFactory : ${SAFE_PROXY_FACTORY_V141}"
echo "FallbackHandler  : ${SAFE_FALLBACK_V141}"
echo "Owners           : ${OWNERS_LITERAL}"
echo "Threshold        : ${THRESHOLD} of ${#OWNER_ARR[@]}"
echo "Salt Nonce       : ${SALT_NONCE}"
echo ""

BASE_SAFE="$(predict_on_rpc "${BASE_MAINNET_RPC_URL}")"
RH_SAFE="$(predict_on_rpc "${ROBINHOOD_RPC_URL}")"

if [ "${BASE_SAFE}" != "${RH_SAFE}" ]; then
  echo "FAIL: predicted Safe addresses diverged (Base=${BASE_SAFE}, Robinhood=${RH_SAFE})" >&2
  exit 1
fi

BASE_CODE="$(cast code "${BASE_SAFE}" --rpc-url "${BASE_MAINNET_RPC_URL}")"
RH_CODE="$(cast code "${RH_SAFE}" --rpc-url "${ROBINHOOD_RPC_URL}")"
BASE_STATE=$([ "${BASE_CODE}" != "0x" ] && echo "ALREADY DEPLOYED" || echo "COUNTERFACTUAL (not yet deployed)")
RH_STATE=$([ "${RH_CODE}" != "0x" ] && echo "ALREADY DEPLOYED" || echo "COUNTERFACTUAL (not yet deployed)")

echo "OK   [safe-parity]: IDENTICAL deterministic PLATFORM_TREASURY Safe v1.4.1"
echo "  PLATFORM_TREASURY : ${BASE_SAFE}"
echo "  Base (8453)       : ${BASE_STATE}"
echo "  Robinhood (4663)  : ${RH_STATE}"
echo ""
echo "Next step (zero-broadcast 2-chain protocol parity dry-run):"
echo "  PLATFORM_TREASURY=${BASE_SAFE} BOOTSTRAPPER=<YOUR_EOA> bash scripts/check-mainnet-readiness.sh"
echo ""
echo "When ready to deploy this exact Safe on each chain (gas only; any EOA can submit):"
echo "  cast send ${SAFE_PROXY_FACTORY_V141} 'createProxyWithNonce(address,bytes,uint256)' ${SAFE_L2_V141} ${INIT_DATA} ${SALT_NONCE} --rpc-url <RPC_URL> --account <KEYSTORE_OR_LEDGER>"
