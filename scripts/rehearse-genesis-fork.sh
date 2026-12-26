#!/usr/bin/env bash
# scripts/rehearse-genesis-fork.sh
# Strictly local, zero-gas end-to-end Base Mainnet (8453) launch rehearsal on an ephemeral
# Anvil fork of live Base Mainnet state. Proves:
#   1. Canonical Safe v1.4.1 2-of-3 PLATFORM_TREASURY deployment via Base SafeProxyFactory
#   2. Audited v1 DeployProtocol.s.sol (8 singletons via Arachnid CREATE2 + bindHook)
#   3. Genesis Token #1 ("TheSafest" / "$SAFEST") launch via TokenFactory with ratified Charter params
#   4. Independent buy execution + ETH fee routing to the Safe multisig (direct push or pull claim)
# Never touches packages/contracts/deployments/ and never broadcasts to any live network.
set -euo pipefail

export PATH="${HOME}/.foundry/bin:${PATH}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

if [ -z "${BASE_MAINNET_RPC_URL:-}" ] && [ -f "${ROOT_DIR}/packages/contracts/.env" ]; then
  while IFS= read -r line || [ -n "${line}" ]; do
    case "${line}" in
      BASE_MAINNET_RPC_URL=*)
        val="${line#*=}"
        val="${val%\"}"; val="${val#\"}"
        val="${val%\'}"; val="${val#\'}"
        if [ -n "${val}" ]; then
          export BASE_MAINNET_RPC_URL="${val}"
        fi
        break
        ;;
    esac
  done < "${ROOT_DIR}/packages/contracts/.env"
fi

BASE_MAINNET_RPC_URL="${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}"

# Canonical Base Mainnet Safe v1.4.1 singletons
SAFE_L2_V141="0x29fcB43b46531BcA003ddC8FCB67FFE91900C762"
SAFE_PROXY_FACTORY_V141="0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67"
SAFE_FALLBACK_V141="0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99"
ZERO_ADDR="0x0000000000000000000000000000000000000000"
SAFE_SALT_NONCE="8453466301"

# Ephemeral local Anvil default test accounts (never real user keys)
BOOTSTRAPPER="0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
BOOTSTRAPPER_PK="0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
OWNER_1="0x70997970C51812dc3A010C7d01b50e0d17dc79C8"
OWNER_2="0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC"
OWNER_3="0x90F79bf6EB2c4f870365E785982E1f101E93b906"
BUYER="0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65"
BUYER_PK="0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a"

TMP_DIR="$(mktemp -d)"
ANVIL_PID=""

cleanup() {
  if [ -n "${ANVIL_PID}" ] && kill -0 "${ANVIL_PID}" 2>/dev/null; then
    kill "${ANVIL_PID}" 2>/dev/null || true
    wait "${ANVIL_PID}" 2>/dev/null || true
  fi
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT INT TERM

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

assert_eq_str() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [ "${actual}" != "${expected}" ]; then
    echo "FAIL [${label}]: got '${actual}', expected '${expected}'" >&2
    exit 1
  fi
  echo "OK   [${label}]: ${actual}"
}

ANVIL_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
FORK_RPC="http://127.0.0.1:${ANVIL_PORT}"

REDACTED_UPSTREAM_RPC="$(printf '%s' "${BASE_MAINNET_RPC_URL}" | sed -E 's|^([^:/]+://)([^/@]+@)?([^/?#]+).*|\1\3|')"
echo "================================================================="
echo "  TheSafe.st Zero-Gas Base Mainnet (8453) Genesis Fork Rehearsal"
echo "================================================================="
echo "Upstream RPC : ${REDACTED_UPSTREAM_RPC}"
echo "Local Fork   : ${FORK_RPC} (ephemeral, zero real ETH spent)"

anvil \
  --fork-url "${BASE_MAINNET_RPC_URL}" \
  --chain-id 8453 \
  --host 127.0.0.1 \
  --port "${ANVIL_PORT}" \
  --gas-limit 30000000 \
  --code-size-limit 24576 \
  --silent > "${TMP_DIR}/anvil.log" 2>&1 &
ANVIL_PID=$!

READY=false
for _ in $(seq 1 40); do
  if cid="$(cast chain-id --rpc-url "${FORK_RPC}" 2>/dev/null)" && [ "${cid}" = "8453" ]; then
    READY=true
    break
  fi
  sleep 0.5
done
if [ "${READY}" != true ]; then
  echo "FAIL [anvil-fork]: timed out waiting for local Base Mainnet fork" >&2
  cat "${TMP_DIR}/anvil.log" >&2
  exit 1
fi
FORK_BLOCK="$(cast block-number --rpc-url "${FORK_RPC}")"
echo "OK   [anvil-fork]: live Base Mainnet (8453) forked locally at block #${FORK_BLOCK}"

# 1. Deploy deterministic 2-of-3 Safe v1.4.1 via canonical Base Mainnet SafeProxyFactory
echo ""
echo "=== Step 1: Deploy Deterministic 2-of-3 Safe v1.4.1 Treasury on Fork ==="
OWNERS_LITERAL="[${OWNER_1},${OWNER_2},${OWNER_3}]"
SAFE_INIT="$(cast calldata \
  "setup(address[],uint256,address,bytes,address,address,uint256,address)" \
  "${OWNERS_LITERAL}" 2 "${ZERO_ADDR}" "0x" "${SAFE_FALLBACK_V141}" "${ZERO_ADDR}" 0 "${ZERO_ADDR}")"

SAFE_ADDR="$(cast call "${SAFE_PROXY_FACTORY_V141}" \
  "createProxyWithNonce(address,bytes,uint256)(address)" \
  "${SAFE_L2_V141}" "${SAFE_INIT}" "${SAFE_SALT_NONCE}" \
  --rpc-url "${FORK_RPC}")"

cast send "${SAFE_PROXY_FACTORY_V141}" \
  "createProxyWithNonce(address,bytes,uint256)" \
  "${SAFE_L2_V141}" "${SAFE_INIT}" "${SAFE_SALT_NONCE}" \
  --rpc-url "${FORK_RPC}" \
  --private-key "${BOOTSTRAPPER_PK}" > "${TMP_DIR}/safe_deploy.log" 2>&1

SAFE_CODE="$(cast code "${SAFE_ADDR}" --rpc-url "${FORK_RPC}")"
if [ "${SAFE_CODE}" = "0x" ]; then
  echo "FAIL [safe-deploy]: no runtime code at predicted Safe ${SAFE_ADDR}" >&2
  exit 1
fi
SAFE_THRESH="$(cast call "${SAFE_ADDR}" "getThreshold()(uint256)" --rpc-url "${FORK_RPC}")"
assert_eq_str "safe-v1.4.1:threshold" "${SAFE_THRESH}" "2"
echo "OK   [safe-v1.4.1:deployed]: ${SAFE_ADDR} (2-of-3 canonical SafeL2 proxy)"

# 2. Deploy all 8 audited v1 singletons via DeployProtocol.s.sol (WRITE_MANIFEST=false)
echo ""
echo "=== Step 2: Deploy All 8 Singletons via Arachnid CREATE2 (Live Base V4) ==="
(
  cd "${ROOT_DIR}/packages/contracts"
  WRITE_MANIFEST=false \
  PLATFORM_TREASURY="${SAFE_ADDR}" \
  BOOTSTRAPPER="${BOOTSTRAPPER}" \
  forge script script/DeployProtocol.s.sol:DeployProtocol \
    --rpc-url "${FORK_RPC}" \
    --private-key "${BOOTSTRAPPER_PK}" \
    --broadcast > "${TMP_DIR}/deploy_protocol.log" 2>&1
)

FACTORY_ADDR="$(grep -E 'TokenFactory:' "${TMP_DIR}/deploy_protocol.log" | tail -n 1 | awk '{print $NF}')"
REGISTRY_ADDR="$(grep -E 'SiblingRegistry:' "${TMP_DIR}/deploy_protocol.log" | tail -n 1 | awk '{print $NF}')"
HOOK_ADDR="$(grep -E 'SafeSuperHook:' "${TMP_DIR}/deploy_protocol.log" | tail -n 1 | awk '{print $NF}')"

if [ -z "${FACTORY_ADDR}" ] || [ -z "${REGISTRY_ADDR}" ] || [ -z "${HOOK_ADDR}" ]; then
  echo "FAIL [deploy-protocol]: failed to parse singleton addresses" >&2
  tail -n 40 "${TMP_DIR}/deploy_protocol.log" >&2
  exit 1
fi

assert_eq_addr "TokenFactory.hook" "$(cast call "${FACTORY_ADDR}" "hook()(address)" --rpc-url "${FORK_RPC}")" "${HOOK_ADDR}"
assert_eq_addr "TokenFactory.siblingRegistry" "$(cast call "${FACTORY_ADDR}" "siblingRegistry()(address)" --rpc-url "${FORK_RPC}")" "${REGISTRY_ADDR}"
assert_eq_addr "TokenFactory.platformTreasury" "$(cast call "${FACTORY_ADDR}" "platformTreasury()(address)" --rpc-url "${FORK_RPC}")" "${SAFE_ADDR}"
assert_eq_addr "SiblingRegistry.factory" "$(cast call "${REGISTRY_ADDR}" "factory()(address)" --rpc-url "${FORK_RPC}")" "${FACTORY_ADDR}"
assert_eq_addr "SafeSuperHook.siblingRegistry" "$(cast call "${HOOK_ADDR}" "siblingRegistry()(address)" --rpc-url "${FORK_RPC}")" "${REGISTRY_ADDR}"

# 3. Launch Token #1: TheSafest ($SAFEST) with exact ratified Genesis Charter params
echo ""
echo "=== Step 3: Launch Genesis Token #1 (TheSafest / \$SAFEST) ==="
# LaunchParams: (name, symbol, lockupPeriod=7d, buyFee=100, sellFee=100, preset=1 Standard, venue=0 V4, creatorPayout=SAFE_ADDR)
PRED_OUT="$(cast call "${FACTORY_ADDR}" \
  "predictSuite(address,uint256,string,string,uint8)(bytes32,(address,address,address,address,address,address,address))" \
  "${BOOTSTRAPPER}" 0 "TheSafest" "SAFEST" 0 \
  --rpc-url "${FORK_RPC}")"
PRED_TOKEN="$(printf '%s\n' "${PRED_OUT}" | python3 -c 'import re, sys; print(re.findall(r"(?<![0-9a-fA-F])0x[0-9a-fA-F]{40}(?![0-9a-fA-F])", sys.stdin.read())[0])')"
echo "Predicted Token #1 : ${PRED_TOKEN}"

cast send "${FACTORY_ADDR}" \
  "launchToken((string,string,uint256,uint16,uint16,uint8,uint8,address))" \
  "(\"TheSafest\",\"SAFEST\",604800,100,100,1,0,${SAFE_ADDR})" \
  --value 0.005ether \
  --gas-limit 16500000 \
  --rpc-url "${FORK_RPC}" \
  --private-key "${BOOTSTRAPPER_PK}" > "${TMP_DIR}/genesis_launch.log" 2>&1

LAUNCH_COUNT="$(cast call "${REGISTRY_ADDR}" "launchCount()(uint256)" --rpc-url "${FORK_RPC}")"
assert_eq_str "SiblingRegistry.launchCount" "${LAUNCH_COUNT}" "1"

LAUNCH_REC="$(cast call "${REGISTRY_ADDR}" \
  "getLaunchByToken(address)((address,address,address,address,address,address,address,address,uint8,uint8,uint256))" \
  "${PRED_TOKEN}" --rpc-url "${FORK_RPC}")"
REC_ADDRS=($(printf '%s\n' "${LAUNCH_REC}" | python3 -c 'import re, sys; print("\n".join(re.findall(r"(?<![0-9a-fA-F])0x[0-9a-fA-F]{40}(?![0-9a-fA-F])", sys.stdin.read())))'))
GENESIS_TOKEN="${REC_ADDRS[0]}"
GENESIS_CURVE="${REC_ADDRS[1]}"
GENESIS_GOV="${REC_ADDRS[6]}"

assert_eq_addr "Genesis.token" "${GENESIS_TOKEN}" "${PRED_TOKEN}"
assert_eq_str "Genesis.name" "$(cast call "${GENESIS_TOKEN}" "name()(string)" --rpc-url "${FORK_RPC}" | tr -d '"')" "TheSafest"
assert_eq_str "Genesis.symbol" "$(cast call "${GENESIS_TOKEN}" "symbol()(string)" --rpc-url "${FORK_RPC}" | tr -d '"')" "SAFEST"
assert_eq_str "Genesis.lockupPeriod" "$(cast call "${GENESIS_TOKEN}" "lockupPeriod()(uint256)" --rpc-url "${FORK_RPC}" | awk '{print $1}')" "604800"
assert_eq_str "Genesis.buyCreatorFeeBps" "$(cast call "${GENESIS_TOKEN}" "buyCreatorFeeBps()(uint16)" --rpc-url "${FORK_RPC}" | awk '{print $1}')" "100"
assert_eq_str "Genesis.sellCreatorFeeBps" "$(cast call "${GENESIS_TOKEN}" "sellCreatorFeeBps()(uint16)" --rpc-url "${FORK_RPC}" | awk '{print $1}')" "100"
assert_eq_addr "CTOGovernor.creatorPayoutAddress" "$(cast call "${GENESIS_GOV}" "creatorPayoutAddress()(address)" --rpc-url "${FORK_RPC}")" "${SAFE_ADDR}"

# 4. Execute independent buyer purchase & verify ETH fee settlement to Safe v1.4.1
echo ""
echo "=== Step 4: Independent Buy & Safe v1.4.1 ETH Fee Settlement ==="
SAFE_BAL_BEFORE="$(cast balance "${SAFE_ADDR}" --rpc-url "${FORK_RPC}")"
SAFE_PENDING_BEFORE="$(cast call "${GENESIS_CURVE}" "pendingPayouts(address)(uint256)" "${SAFE_ADDR}" --rpc-url "${FORK_RPC}" | awk '{print $1}')"

cast send "${GENESIS_CURVE}" "buy(uint256)" 1 \
  --value 0.005ether \
  --rpc-url "${FORK_RPC}" \
  --private-key "${BUYER_PK}" > "${TMP_DIR}/buyer_trade.log" 2>&1

BUYER_TOKENS="$(cast call "${GENESIS_TOKEN}" "balanceOf(address)(uint256)" "${BUYER}" --rpc-url "${FORK_RPC}" | awk '{print $1}')"
SAFE_BAL_AFTER="$(cast balance "${SAFE_ADDR}" --rpc-url "${FORK_RPC}")"
SAFE_PENDING_AFTER="$(cast call "${GENESIS_CURVE}" "pendingPayouts(address)(uint256)" "${SAFE_ADDR}" --rpc-url "${FORK_RPC}" | awk '{print $1}')"
TOTAL_SUPPLY="$(cast call "${GENESIS_TOKEN}" "totalSupply()(uint256)" --rpc-url "${FORK_RPC}" | awk '{print $1}')"

python3 - "${BUYER_TOKENS}" "${TOTAL_SUPPLY}" "${SAFE_BAL_BEFORE}" "${SAFE_BAL_AFTER}" "${SAFE_PENDING_BEFORE}" "${SAFE_PENDING_AFTER}" <<'PY'
import sys
buyer_tokens, supply, bal_b, bal_a, pend_b, pend_a = [int(x) for x in sys.argv[1:]]
assert buyer_tokens > 0, f"buyer received 0 tokens"
assert 0 < supply < 10**27, f"expected 30 bps burn to reduce supply below 1e27, got {supply}"
direct_delta = bal_a - bal_b
pending_delta = pend_a - pend_b
assert direct_delta > 0 or pending_delta > 0, (
    f"Safe received neither direct ETH ({direct_delta}) nor pendingPayouts ({pending_delta})"
)
mode = "direct ETH push (<= 20k gas)" if direct_delta > 0 else "pull-fallback pendingPayouts"
print(f"OK   [buyer-trade]: buyer received {buyer_tokens / 1e18:,.2f} SAFEST; supply burned to {supply / 1e18:,.2f}")
print(f"OK   [safe-eth-routing]: +{direct_delta + pending_delta} wei settled via {mode}")
PY

# If any fee was credited to pendingPayouts, verify Safe pull-claim delivers ETH cleanly.
if [ "${SAFE_PENDING_AFTER}" != "0" ]; then
  cast rpc anvil_impersonateAccount "${SAFE_ADDR}" --rpc-url "${FORK_RPC}" >/dev/null
  cast rpc anvil_setBalance "${SAFE_ADDR}" "0x16345785D8A0000" --rpc-url "${FORK_RPC}" >/dev/null
  cast send "${GENESIS_CURVE}" "claimPendingPayout()" \
    --from "${SAFE_ADDR}" --unlocked \
    --rpc-url "${FORK_RPC}" > "${TMP_DIR}/claim_pending.log" 2>&1
  SAFE_PENDING_CLEARED="$(cast call "${GENESIS_CURVE}" "pendingPayouts(address)(uint256)" "${SAFE_ADDR}" --rpc-url "${FORK_RPC}" | awk '{print $1}')"
  assert_eq_str "safe-pull-claim:pendingPayouts" "${SAFE_PENDING_CLEARED}" "0"
fi

echo ""
echo "================================================================="
echo "  ALL BASE MAINNET (8453) GENESIS FORK REHEARSAL CHECKS PASSED!"
echo "================================================================="
