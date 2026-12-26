#!/usr/bin/env bash
# scripts/check-live-health.sh
# End-to-end production/staging uptime, readiness, and on-chain verifier health check.
# Exits non-zero if any frontend route, API readiness check, or on-chain verifier probe fails.
set -euo pipefail

WEB_BASE="${WEB_BASE:-https://thesafe.st}"
API_BASE="${API_BASE:-https://api.thesafe.st}"
REFERENCE_CHAIN_ID="${REFERENCE_CHAIN_ID:-84532}"
REFERENCE_TOKEN="${REFERENCE_TOKEN:-0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE}"

check_http_200() {
  local url="$1"
  local label="$2"
  local code
  code=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 15 "${url}")
  if [ "${code}" != "200" ]; then
    echo "FAIL [${label}]: expected HTTP 200 from ${url}, got ${code}" >&2
    return 1
  fi
  echo "OK   [${label}]: HTTP 200 (${url})"
}

echo "=== TheSafe.st Live Health & Readiness Monitor ==="

# 1. API Readiness (/health/ready returns 200 only when Postgres is up and indexers are fresh)
READY_BODY=$(curl -sS --max-time 15 -w "\n%{http_code}" "${API_BASE}/health/ready")
READY_CODE=$(printf '%s\n' "${READY_BODY}" | tail -n 1)
READY_JSON=$(printf '%s\n' "${READY_BODY}" | sed '$d')
if [ "${READY_CODE}" != "200" ]; then
  echo "FAIL [api-ready]: HTTP ${READY_CODE} from ${API_BASE}/health/ready" >&2
  echo "${READY_JSON}" >&2
  exit 1
fi
if ! printf '%s' "${READY_JSON}" | grep -q '"status":"ok"'; then
  echo "FAIL [api-ready]: readiness payload did not report status=ok" >&2
  echo "${READY_JSON}" >&2
  exit 1
fi
echo "OK   [api-ready]: HTTP 200 status=ok (${API_BASE}/health/ready)"

# 2. Core Frontend Routes & Public Open-Review Archive
check_http_200 "${WEB_BASE}/" "web-explorer"
check_http_200 "${WEB_BASE}/launch" "web-launch"
check_http_200 "${WEB_BASE}/whitepaper" "web-whitepaper"
check_http_200 "${WEB_BASE}/genesis" "web-genesis"
check_http_200 "${WEB_BASE}/audit" "web-audit"
check_http_200 "${WEB_BASE}/downloads/thesafest-audit-v1.0.0-rc1.tar.gz" "web-audit-tarball"
check_http_200 "${WEB_BASE}/.well-known/security.txt" "web-security-txt"
check_http_200 "${WEB_BASE}/sitemap.xml" "web-sitemap"
check_http_200 "${WEB_BASE}/verify" "web-verify"

# 3. Public Read-Only On-Chain Verifier API (§8.7)
VERIFY_URL="${API_BASE}/api/v1/verify/${REFERENCE_CHAIN_ID}/${REFERENCE_TOKEN}"
VERIFY_BODY=$(curl -sS --max-time 20 -w "\n%{http_code}" "${VERIFY_URL}")
VERIFY_CODE=$(printf '%s\n' "${VERIFY_BODY}" | tail -n 1)
VERIFY_JSON=$(printf '%s\n' "${VERIFY_BODY}" | sed '$d')
if [ "${VERIFY_CODE}" != "200" ]; then
  echo "FAIL [onchain-verify]: HTTP ${VERIFY_CODE} from ${VERIFY_URL}" >&2
  echo "${VERIFY_JSON}" >&2
  exit 1
fi
if ! printf '%s' "${VERIFY_JSON}" | grep -q '"verified":true' || ! printf '%s' "${VERIFY_JSON}" | grep -q '"source":"on_chain_rpc_only"'; then
  echo "FAIL [onchain-verify]: expected verified=true and source=on_chain_rpc_only" >&2
  echo "${VERIFY_JSON}" >&2
  exit 1
fi
echo "OK   [onchain-verify]: HTTP 200 verified=true on-chain RPC (${VERIFY_URL})"

# 4. Public OpenAPI 3.1 Specification for Scanners & Wallets
SPEC_URL="${API_BASE}/api/v1/verify/openapi.json"
SPEC_BODY=$(curl -sS --max-time 15 -w "\n%{http_code}" "${SPEC_URL}")
SPEC_CODE=$(printf '%s\n' "${SPEC_BODY}" | tail -n 1)
SPEC_JSON=$(printf '%s\n' "${SPEC_BODY}" | sed '$d')
if [ "${SPEC_CODE}" != "200" ]; then
  echo "FAIL [verify-openapi]: HTTP ${SPEC_CODE} from ${SPEC_URL}" >&2
  exit 1
fi
if ! printf '%s' "${SPEC_JSON}" | grep -q '"openapi":"3.1.0"' || ! printf '%s' "${SPEC_JSON}" | grep -q '/api/v1/verify/{chain_id}/{address}'; then
  echo "FAIL [verify-openapi]: OpenAPI 3.1 payload missing expected spec fields" >&2
  exit 1
fi
echo "OK   [verify-openapi]: HTTP 200 OpenAPI 3.1.0 (${SPEC_URL})"

echo "All live health and on-chain verification probes PASSED."
