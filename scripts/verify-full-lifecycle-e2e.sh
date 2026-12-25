#!/usr/bin/env bash
# scripts/verify-full-lifecycle-e2e.sh
# Self-contained local full-stack E2E verification harness:
# Anvil (31337) + etched LocalMulticall3 + real V4 deployment/launch/graduation/swap/FDC/CTO
# + ephemeral Postgres container + real Rust safest-api indexer + SvelteKit web + Playwright.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${HOME}/.foundry/bin:${PATH}"

ANVIL_PORT="${ANVIL_PORT:-8545}"
PG_PORT="${PG_PORT:-55432}"
API_PORT="${API_PORT:-18080}"
WEB_PORT="${WEB_PORT:-4174}"
ANVIL_RPC="http://127.0.0.1:${ANVIL_PORT}"
API_URL="http://127.0.0.1:${API_PORT}"
WEB_URL="http://127.0.0.1:${WEB_PORT}"
MC3_ADDRESS="0xcA11bde05977b3631167028862bE2a173976CA11"
ARACHNID_CREATE2="0x4e59b44847b379578588920cA78FbF26c0B4956C"

TMP_DIR="$(mktemp -d /tmp/safest-e2e-XXXXXX)"
PG_CONTAINER="safest_e2e_pg_$$"
ANVIL_PID=""
API_PID=""
WEB_PID=""

cleanup() {
  local rc=$?
  if [ "${rc}" -ne 0 ]; then
    echo "=== E2E FAILED (exit ${rc}); dumping recent logs ==="
    for f in anvil.log deploy.log graduate.log cto.log api.log web.log; do
      if [ -f "${TMP_DIR}/${f}" ]; then
        echo "--- tail ${f} ---"
        tail -n 40 "${TMP_DIR}/${f}" || true
      fi
    done
  fi
  [ -n "${WEB_PID}" ] && kill "${WEB_PID}" 2>/dev/null || true
  [ -n "${API_PID}" ] && kill "${API_PID}" 2>/dev/null || true
  [ -n "${ANVIL_PID}" ] && kill "${ANVIL_PID}" 2>/dev/null || true
  docker rm -f "${PG_CONTAINER}" >/dev/null 2>&1 || true
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

extract_var() {
  local key="$1"
  local file="$2"
  grep -E "^[[:space:]]*${key}=" "${file}" | tail -n 1 | sed -E "s/^[[:space:]]*${key}=[[:space:]]*//" | tr -d '\r'
}

for cmd in forge cast anvil docker cargo pnpm node curl; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: required tool '${cmd}' not found on PATH" >&2
    exit 1
  fi
done

echo "=== 1. Compiling contracts and extracting LocalMulticall3 bytecode ==="
(cd "${ROOT_DIR}/packages/contracts" && forge build --skip "test/unit/**" --skip "test/fork/**" --skip "test/fuzz/**" --skip "test/invariant/**" >/dev/null)
MC3_CODE="$(cd "${ROOT_DIR}/packages/contracts" && forge inspect script/SeedAnvilE2E.s.sol:LocalMulticall3 deployedBytecode)"

echo "=== 2. Starting local Anvil (chain 31337) on port ${ANVIL_PORT} ==="
anvil \
  --chain-id 31337 \
  --host 127.0.0.1 \
  --port "${ANVIL_PORT}" \
  --block-base-fee-per-gas 0 \
  --gas-limit 300000000 \
  --timestamp 1750000000 \
  >"${TMP_DIR}/anvil.log" 2>&1 &
ANVIL_PID=$!

for _ in $(seq 1 40); do
  if cast block-number --rpc-url "${ANVIL_RPC}" >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
cast block-number --rpc-url "${ANVIL_RPC}" >/dev/null

echo "=== 3. Mining initial blocks and etching LocalMulticall3 at ${MC3_ADDRESS} ==="
cast rpc anvil_mine 10 --rpc-url "${ANVIL_RPC}" >/dev/null
cast rpc anvil_setCode "${MC3_ADDRESS}" "${MC3_CODE}" --rpc-url "${ANVIL_RPC}" >/dev/null
cast call "${MC3_ADDRESS}" "getCurrentBlockTimestamp()(uint256)" --rpc-url "${ANVIL_RPC}" >/dev/null

echo "=== 4. Stage 1: Deploying protocol + launching Anvil Shield (ASHD) ==="
(
  cd "${ROOT_DIR}/packages/contracts"
  forge script script/SeedAnvilE2E.s.sol:SeedAnvilE2E \
    --sig "deployAndLaunch()" \
    --rpc-url "${ANVIL_RPC}" \
    --broadcast \
    --gas-limit 300000000 \
    >"${TMP_DIR}/deploy.log" 2>&1
)

E2E_DEPLOY_BLOCK="$(extract_var E2E_DEPLOY_BLOCK "${TMP_DIR}/deploy.log")"
E2E_BOOTSTRAPPER="$(extract_var E2E_BOOTSTRAPPER "${TMP_DIR}/deploy.log")"
E2E_PLATFORM_TREASURY="$(extract_var E2E_PLATFORM_TREASURY "${TMP_DIR}/deploy.log")"
E2E_POOL_MANAGER="$(extract_var E2E_POOL_MANAGER "${TMP_DIR}/deploy.log")"
E2E_POSITION_MANAGER="$(extract_var E2E_POSITION_MANAGER "${TMP_DIR}/deploy.log")"
E2E_V2_FACTORY="$(extract_var E2E_V2_FACTORY "${TMP_DIR}/deploy.log")"
E2E_V2_ROUTER="$(extract_var E2E_V2_ROUTER "${TMP_DIR}/deploy.log")"
E2E_WETH="$(extract_var E2E_WETH "${TMP_DIR}/deploy.log")"
E2E_V4_SWAP_HELPER="$(extract_var E2E_V4_SWAP_HELPER "${TMP_DIR}/deploy.log")"
E2E_TOKEN_DEPLOYER="$(extract_var E2E_TOKEN_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_CURVE_DEPLOYER="$(extract_var E2E_CURVE_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_ADAPTER_DEPLOYER="$(extract_var E2E_ADAPTER_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_TREASURY_DEPLOYER="$(extract_var E2E_TREASURY_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_GOVERNANCE_DEPLOYER="$(extract_var E2E_GOVERNANCE_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_TOKEN_FACTORY="$(extract_var E2E_TOKEN_FACTORY "${TMP_DIR}/deploy.log")"
E2E_SIBLING_REGISTRY="$(extract_var E2E_SIBLING_REGISTRY "${TMP_DIR}/deploy.log")"
E2E_SAFE_SUPER_HOOK="$(extract_var E2E_SAFE_SUPER_HOOK "${TMP_DIR}/deploy.log")"
E2E_HOOK_SALT="$(extract_var E2E_HOOK_SALT "${TMP_DIR}/deploy.log")"
E2E_SALT_TOKEN_DEPLOYER="$(extract_var E2E_SALT_TOKEN_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_SALT_CURVE_DEPLOYER="$(extract_var E2E_SALT_CURVE_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_SALT_ADAPTER_DEPLOYER="$(extract_var E2E_SALT_ADAPTER_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_SALT_TREASURY_DEPLOYER="$(extract_var E2E_SALT_TREASURY_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_SALT_GOVERNANCE_DEPLOYER="$(extract_var E2E_SALT_GOVERNANCE_DEPLOYER "${TMP_DIR}/deploy.log")"
E2E_SALT_TOKEN_FACTORY="$(extract_var E2E_SALT_TOKEN_FACTORY "${TMP_DIR}/deploy.log")"
E2E_TOKEN="$(extract_var E2E_TOKEN "${TMP_DIR}/deploy.log")"
E2E_CURVE="$(extract_var E2E_CURVE "${TMP_DIR}/deploy.log")"
E2E_FDC="$(extract_var E2E_FDC "${TMP_DIR}/deploy.log")"
E2E_GOVERNOR="$(extract_var E2E_GOVERNOR "${TMP_DIR}/deploy.log")"

echo "Launched Anvil Shield (ASHD): ${E2E_TOKEN}"

mkdir -p "${TMP_DIR}/deployments"
cat >"${TMP_DIR}/deployments/31337.json" <<EOF
{
  "arachnidCreate2": "${ARACHNID_CREATE2}",
  "bootstrapper": "${E2E_BOOTSTRAPPER}",
  "chainConfig": {
    "openingPerBlockCapBps": 50,
    "poolManager": "${E2E_POOL_MANAGER}",
    "positionManager": "${E2E_POSITION_MANAGER}",
    "v2Factory": "${E2E_V2_FACTORY}",
    "v2Router": "${E2E_V2_ROUTER}",
    "weth": "${E2E_WETH}"
  },
  "chainId": 31337,
  "contracts": {
    "adapterDeployer": "${E2E_ADAPTER_DEPLOYER}",
    "curveDeployer": "${E2E_CURVE_DEPLOYER}",
    "governanceDeployer": "${E2E_GOVERNANCE_DEPLOYER}",
    "safeSuperHook": "${E2E_SAFE_SUPER_HOOK}",
    "siblingRegistry": "${E2E_SIBLING_REGISTRY}",
    "tokenDeployer": "${E2E_TOKEN_DEPLOYER}",
    "tokenFactory": "${E2E_TOKEN_FACTORY}",
    "treasuryDeployer": "${E2E_TREASURY_DEPLOYER}"
  },
  "deployedAtBlock": ${E2E_DEPLOY_BLOCK},
  "platformTreasury": "${E2E_PLATFORM_TREASURY}",
  "salts": {
    "adapterDeployer": "${E2E_SALT_ADAPTER_DEPLOYER}",
    "curveDeployer": "${E2E_SALT_CURVE_DEPLOYER}",
    "governanceDeployer": "${E2E_SALT_GOVERNANCE_DEPLOYER}",
    "safeSuperHook": "${E2E_HOOK_SALT}",
    "tokenDeployer": "${E2E_SALT_TOKEN_DEPLOYER}",
    "tokenFactory": "${E2E_SALT_TOKEN_FACTORY}",
    "treasuryDeployer": "${E2E_SALT_TREASURY_DEPLOYER}"
  }
}
EOF

echo "=== 5. Stage 2: Warping past opening phase, graduating curve, V4 swap, and FDC collect ==="
cast rpc evm_increaseTime 1000 --rpc-url "${ANVIL_RPC}" >/dev/null
cast rpc evm_mine --rpc-url "${ANVIL_RPC}" >/dev/null
(
  cd "${ROOT_DIR}/packages/contracts"
  E2E_TOKEN="${E2E_TOKEN}" \
  E2E_CURVE="${E2E_CURVE}" \
  E2E_FDC="${E2E_FDC}" \
  E2E_SAFE_SUPER_HOOK="${E2E_SAFE_SUPER_HOOK}" \
  E2E_V4_SWAP_HELPER="${E2E_V4_SWAP_HELPER}" \
  forge script script/SeedAnvilE2E.s.sol:SeedAnvilE2E \
    --sig "graduateAndSwap()" \
    --rpc-url "${ANVIL_RPC}" \
    --broadcast \
    --gas-limit 300000000 \
    >"${TMP_DIR}/graduate.log" 2>&1
)

echo "=== 6. Stage 3: Warping +15 days and submitting CTO Proposal #1 ==="
cast rpc evm_increaseTime 1296000 --rpc-url "${ANVIL_RPC}" >/dev/null
cast rpc evm_mine --rpc-url "${ANVIL_RPC}" >/dev/null
(
  cd "${ROOT_DIR}/packages/contracts"
  E2E_GOVERNOR="${E2E_GOVERNOR}" \
  forge script script/SeedAnvilE2E.s.sol:SeedAnvilE2E \
    --sig "proposeCto()" \
    --rpc-url "${ANVIL_RPC}" \
    --broadcast \
    --gas-limit 300000000 \
    >"${TMP_DIR}/cto.log" 2>&1
)
cast rpc evm_mine --rpc-url "${ANVIL_RPC}" >/dev/null

echo "=== 7. Starting ephemeral PostgreSQL 16 container on port ${PG_PORT} ==="
docker run -d --rm \
  --name "${PG_CONTAINER}" \
  -e POSTGRES_USER=safest_user \
  -e POSTGRES_PASSWORD=safest_password \
  -e POSTGRES_DB=safest_db \
  -p "127.0.0.1:${PG_PORT}:5432" \
  postgres:16-alpine >/dev/null

for _ in $(seq 1 60); do
  if docker exec "${PG_CONTAINER}" pg_isready -U safest_user -d safest_db >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
docker exec "${PG_CONTAINER}" pg_isready -U safest_user -d safest_db >/dev/null
docker exec -i "${PG_CONTAINER}" psql -U safest_user -d safest_db <"${ROOT_DIR}/infrastructure/init-db.sql" >/dev/null

echo "=== 8. Building and starting Rust safest-api indexer on port ${API_PORT} ==="
(cd "${ROOT_DIR}" && cargo build --manifest-path apps/api/Cargo.toml --bin safest-api >/dev/null)

HOST=127.0.0.1 \
PORT="${API_PORT}" \
DATABASE_URL="postgres://safest_user:safest_password@127.0.0.1:${PG_PORT}/safest_db" \
VALKEY_URL="disabled" \
DEPLOYMENTS_DIR="${TMP_DIR}/deployments" \
ANVIL_RPC_URL="${ANVIL_RPC}" \
POLL_INTERVAL_MS=500 \
LOG_CHUNK_SIZE=1000 \
FINALITY_CONFIRMATIONS=0 \
CORS_ORIGIN="*" \
INDEXER_ENABLED=true \
"${ROOT_DIR}/target/debug/safest-api" >"${TMP_DIR}/api.log" 2>&1 &
API_PID=$!

echo "=== 9. Waiting for safest-api to index graduated suite and CTO proposal ==="
INDEXED=0
for _ in $(seq 1 90); do
  if BODY="$(curl -fsS "${API_URL}/api/v1/launches/31337/${E2E_TOKEN}" 2>/dev/null)"; then
    if printf '%s' "${BODY}" | node -e "
      const d = JSON.parse(require('fs').readFileSync(0, 'utf8'));
      const ok = Boolean(d?.launch?.graduated) && Array.isArray(d?.live?.ctoProposals) && d.live.ctoProposals.length >= 1;
      process.exit(ok ? 0 : 1);
    "; then
      INDEXED=1
      break
    fi
  fi
  sleep 0.5
done
if [ "${INDEXED}" -ne 1 ]; then
  echo "ERROR: safest-api did not index graduated Anvil Shield with CTO proposal within 45s" >&2
  exit 1
fi
echo "Indexed graduated Anvil Shield + active CTO Proposal #1 cleanly."

echo "=== 10. Starting SvelteKit dev server on port ${WEB_PORT} ==="
(
  cd "${ROOT_DIR}/apps/web"
  PUBLIC_API_URL="${API_URL}" \
  PUBLIC_DEFAULT_CHAIN_ID="31337" \
  pnpm exec vite dev --host 127.0.0.1 --port "${WEB_PORT}" --strictPort \
    >"${TMP_DIR}/web.log" 2>&1
) &
WEB_PID=$!

for _ in $(seq 1 60); do
  if curl -fsS "${WEB_URL}/" >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done
curl -fsS "${WEB_URL}/" >/dev/null

echo "=== 11. Running Playwright full-lifecycle browser verification ==="
(
  cd "${ROOT_DIR}/apps/web"
  PLAYWRIGHT_ANVIL_E2E=1 \
  PLAYWRIGHT_BASE_URL="${WEB_URL}" \
  ANVIL_TOKEN_ADDRESS="${E2E_TOKEN}" \
  ANVIL_API_URL="${API_URL}" \
  pnpm test:e2e:anvil
)

echo "=== FULL-LIFECYCLE E2E PASSED ==="
