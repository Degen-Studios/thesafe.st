# TheSafe.st Public On-Chain Verifier & Scanner Integration Guide

> **Compliance & Security Scope:** Tokens launched through TheSafe.st are **rug-resistant** by verifiable on-chain design, never risk-free. This verifier confirms deterministic factory deployment, registry inclusion, and live contract invariants directly from EVM RPC state; market volatility, liquidity depth, smart-contract risk, and L2 infrastructure risks remain.

This guide is for token scanners, security engines, wallets, block explorers, and DEX aggregators (such as DexScreener, GoPlus, TokenSniffer, BaseScan, Blockscout, and wallet transaction simulators) integrating TheSafe.st `SafeSuperToken` (v1 and v1.1) verification badges and token list assets per [WHITEPAPER.md](WHITEPAPER.md) §8.7.

---

## 1. Zero-Database Public HTTP API

All verifier routes under `/api/v1/verify/*` are:

- **Strictly On-Chain (`source: "on_chain_rpc_only"`):** Every request executes an atomic `Multicall3` read directly against canonical chain RPC state. PostgreSQL and local indexer tables are never read on this path.
- **Public & Open CORS:** Zero API keys or authentication required. Responses set `Access-Control-Allow-Origin: *` and `Cache-Control: public, max-age=15`.
- **Machine-Readable Schema:** OpenAPI 3.1.0 specification served live at:
  - `https://api.thesafe.st/api/v1/verify/openapi.json`
- **Human Verification Portal:** Deep-link users directly to:
  - `https://thesafe.st/verify?chain=<chain_id>&address=<token_address>`
- **Open Security Review & Responsible Disclosure:**
  - Audit portal & scope summary: `https://thesafe.st/audit`
  - Public `v1.0.0-rc1` review archive (SHA-256 verified): `https://thesafe.st/downloads/thesafest-audit-v1.0.0-rc1.tar.gz`
  - RFC 9116 security metadata: `https://thesafe.st/.well-known/security.txt`

### Endpoints

| Method | Path | Purpose |
| --- | --- | --- |
| `GET` | `/api/v1/verify/openapi.json` | OpenAPI 3.1.0 schema for automated client generation |
| `GET` | `/api/v1/verify/{chain_id}/{address}` | Verify an address against every deployed canonical `SiblingRegistry` (v1.1 and v1, newest-first) on a single EVM chain |
| `GET` | `/api/v1/verify/{address}` | Cross-chain scan across all configured chains and protocol versions (Base `8453`, Robinhood Chain `4663`, Base Sepolia `84532`) |
| `GET` | `/api/v1/tokenlist.json` | Public Uniswap Token Lists JSON (alias `/tokenlist.json`) with monotonic version bumps, CORS, ETag/304, and cache headers |
| `GET` | `/api/v1/logos/{chain_id}/{token}.png` | Sanitized, metadata-stripped `256x256` PNG logo (alias `/logos/{chain_id}/{token}.png`) published by the token's creator or CTO owner |

### Classification Taxonomy

| `classification` | `verified` | Meaning for Scanners & Wallets |
| --- | --- | --- |
| `verified_sibling` | `true` | Address is registered in the canonical append-only `SiblingRegistry` deployed by the zero-admin `TokenFactory` on this chain, with live on-chain invariants attached. |
| `unofficial` | `false` | Address is **not** registered in `SiblingRegistry` on this chain. Do **not** render an official TheSafe.st badge. |
| `chain_not_deployed` | `false` | Chain is configured for launch (`8453` Base or `4663` Robinhood Chain) but the v1 factory is not yet deployed there. |
| `unsupported_chain` | `false` | Chain ID is not part of TheSafe.st v1 deployment registry. |

---

## 2. Canonical Registry & Contract Addresses

Multi-version coexistence: the verifier loads every protocol manifest on a chain newest-first (for example `v1.1-8453.json` alongside legacy `8453.json`) in a single `Multicall3` pass, so both v1 and v1.1 tokens return `verified: true` with their matching `registry.siblingRegistry` and `registry.tokenFactory` proof.

| Network | Chain ID | Version & Status | `TokenFactory` | `SiblingRegistry` | `SafeSuperHook` |
| --- | ---: | --- | --- | --- | --- |
| **Base Mainnet** | `8453` | **v1** Live Open Beta (`v1.0.0-rc1`, Self-Audited / External Audit Pending) | `0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1` | `0x936EF18c1B983689503d39d009CBD50F2b040c8a` | `0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC` |
| **Base Mainnet** | `8453` | **v1.1** Single-Chain Factory (Pending Stage B Deploy; manifest `v1.1-8453.json`) | Published on deploy | Published on deploy | Published on deploy |
| **Robinhood Chain** | `4663` | **v1** Live Open Beta (`v1.0.0-rc1`, Self-Audited / External Audit Pending) | `0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1` | `0x936EF18c1B983689503d39d009CBD50F2b040c8a` | `0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC` |
| **Base Sepolia** | `84532` | **v1** Live Staging (`v1.0.0-rc1`, Self-Audited) | `0x5a01D9602F6387f870D19af430e1CB9faA013048` | `0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151` | `0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC` |

---

## 3. Recommended Scanner Checks & Badge Criteria

When `verified === true` and `classification === "verified_sibling"`, scanners can inspect the `invariants` object returned by `/api/v1/verify/{chain_id}/{address}`:

- `invariants.registeredInSiblingRegistry === true`: Immutable append-only registry membership confirmed.
- `invariants.fixedSupplyVerified === true`: `currentTotalSupply <= 1,000,000,000e18` (zero mint authority; only direct 30 bps trade burns and T3 burns reduce supply).
- `registry.zeroAdminFactory === true` and `registry.hookBound === true`: Factory bootstrap completed and permanently locked.
- `invariants.whaleWallBps === 100` (`1.00%` per-wallet cap) and `invariants.maxPriceImpactBps === 300` (`3.00%` single-trade spot impact cap).
- `invariants.buysNeverClosed === true`: Trading and buys are never closed; T2 circuit breaker (`invariants.t2CircuitBreakerActive`) pauses T1 treasury outflows only.
- `invariants.graduated` and `invariants.lpSealed`: When graduated, full-range V4 LP NFT (`invariants.sealedPositionId`) is permanently custodied by the keyless `UniswapV4Adapter` (zero withdrawal path), or V2 LP is permanently burned to `0x...dEaD`.
- `siblings`: Any cross-chain or external sibling attestations recorded in `SiblingRegistry`.

---

## 4. Integration Examples

### 4.1 cURL Quick Check

```bash
# Single-chain on-chain proof (Base Mainnet Genesis Token #1: $SAFEST)
curl -fsS "https://api.thesafe.st/api/v1/verify/8453/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D" | jq .

# Single-chain on-chain proof (Robinhood Chain identical-address sibling: $SAFEST)
curl -fsS "https://api.thesafe.st/api/v1/verify/4663/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D" | jq .

# Multi-chain scan across all configured networks (returns verifiedChains: [4663, 8453])
curl -fsS "https://api.thesafe.st/api/v1/verify/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D" | jq '{verifiedOnAnyChain, verifiedChains}'

# Fetch OpenAPI 3.1.0 schema
curl -fsS "https://api.thesafe.st/api/v1/verify/openapi.json" | jq '.info'
```

### 4.2 TypeScript (HTTP Client)

```ts
export interface SafestVerificationResponse {
  verified: boolean;
  classification: 'verified_sibling' | 'unofficial' | 'chain_not_deployed' | 'unsupported_chain';
  source: 'on_chain_rpc_only';
  chainId: number;
  address: string;
  blockNumber?: number;
  invariants?: {
    registeredInSiblingRegistry: boolean;
    fixedSupplyVerified: boolean;
    lpSealed: boolean;
    graduated: boolean;
    whaleWallBps: number;
    maxPriceImpactBps: number;
    buysNeverClosed: boolean;
    t2CircuitBreakerActive: boolean;
  };
  compliance: string;
}

export async function verifySafeSuperToken(
  chainId: number,
  tokenAddress: string
): Promise<SafestVerificationResponse> {
  const url = `https://api.thesafe.st/api/v1/verify/${chainId}/${tokenAddress}`;
  const res = await fetch(url, { headers: { accept: 'application/json' } });
  if (!res.ok) {
    throw new Error(`TheSafe.st verifier HTTP ${res.status}`);
  }
  return (await res.json()) as SafestVerificationResponse;
}
```

### 4.3 Trustless Direct-RPC Verification (Zero API Dependency)

Scanners that prefer zero reliance on `api.thesafe.st` can verify directly against the canonical `SiblingRegistry` contract on-chain in a single `eth_call`:

```ts
import { createPublicClient, http, parseAbi, zeroAddress, type Address } from 'viem';
import { base } from 'viem/chains';

// Identical CREATE2 address on both Base Mainnet (8453) and Robinhood Chain (4663).
const SIBLING_REGISTRY_MAINNET: Address = '0x936EF18c1B983689503d39d009CBD50F2b040c8a';

const REGISTRY_ABI = parseAbi([
  'function getLaunchByToken(address token) view returns ((bytes32 launchId, address token, address curve, address lpAdapter, address feeDisbursement, address treasury, address boostVault, address governor, address deployer, uint8 venue, uint8 preset, uint40 deployedAt, uint64 lockupPeriod, uint16 buyCreatorFeeBps, uint16 sellCreatorFeeBps))'
]);

const client = createPublicClient({ chain: base, transport: http('https://mainnet.base.org') });

export async function isOfficialSafeSuperTokenOnChain(token: Address): Promise<boolean> {
  const record = await client.readContract({
    address: SIBLING_REGISTRY_MAINNET,
    abi: REGISTRY_ABI,
    functionName: 'getLaunchByToken',
    args: [token]
  });
  return record.token.toLowerCase() === token.toLowerCase() && record.token !== zeroAddress;
}
```

### 4.4 Rust (`reqwest`)

```rust
use serde::Deserialize;

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VerifySummary {
    pub verified: bool,
    pub classification: String,
    pub source: String,
    pub chain_id: u64,
    pub address: String,
}

pub async fn verify_token(chain_id: u64, address: &str) -> Result<VerifySummary, reqwest::Error> {
    let url = format!("https://api.thesafe.st/api/v1/verify/{chain_id}/{address}");
    reqwest::get(url).await?.error_for_status()?.json::<VerifySummary>().await
}
```

---

## 5. Rate Limits, Caching & Best Practices

- **Caching:** Respect `Cache-Control: public, max-age=15`. Immutable suite registry fields (`launch.*`, `registry.*`, `lockupPeriodSeconds`, `buyCreatorFeeBps`, `sellCreatorFeeBps`, `whaleWallBps`, `maxPriceImpactBps`) never change once deployed and may be cached permanently per `(chainId, address)` once `verified === true`.
- **Dynamic Fields:** Only `graduated`, `ethRaised`, `lpSealed`, `sealedPositionId`, `currentTotalSupply`, `t2CircuitBreakerActive`, `currentOwner`, and `creatorPayoutAddress` change over a token's lifecycle.
- **Rate Limits:** Public API applies per-IP token-bucket rate limiting (`120 req/min`, burst `30`). Exceeding limits returns `HTTP 429` with a `Retry-After` header. High-volume indexers should cache immutable registry hits or call `SiblingRegistry.getLaunchByToken(address)` directly on their own archive/RPC node.

---

## 6. Post-Cutover Scanner & Explorer Submission Checklist

Immediately after `packages/contracts/deployments/8453.json` and `packages/contracts/deployments/4663.json` are committed and verified on BaseScan v2, Blockscout, and Sourcify, submit the canonical factory/registry details below:

- [ ] **BaseScan (`8453`) & Blockscout (`4663`):** Confirm all 8 singleton contracts plus all 7 Genesis `$SAFEST` child contracts (`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` suite on both `8453` and `4663`) show verified source and submit public name tags for `TokenFactory`, `SiblingRegistry`, and `SafeSuperHook` (`0x30CC`).
- [ ] **DexScreener:** Submit `TokenFactory` / `SiblingRegistry` protocol metadata, `https://thesafe.st/verify` deep-link pattern, and Genesis `$SAFEST` (`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`, identical address on Base `8453` and Robinhood Chain `4663`) token profiles.
- [ ] **GoPlus Security & TokenSniffer:** Share `https://api.thesafe.st/api/v1/verify/openapi.json`, direct `SiblingRegistry.getLaunchByToken(address)` ABI snippet (Section 4.3), and the `v1.0.0-rc1` public review package (`https://thesafe.st/audit`) so automated scanners recognize immutable `SafeSuperToken` suites and zero-withdrawal V4 LP NFT custody.
- [ ] **Wallet Simulators (MetaMask / Blockaid / Blowfish / Rabby):** Register `thesafe.st` domain, `TokenFactory` address, and `SafeSuperHook` (`0x30CC`) address along with `https://thesafe.st/.well-known/security.txt`.
- [ ] **Token Lists & Logo Aggregators (Uniswap / GeckoTerminal / DeFiLlama):** Subscribe to `https://api.thesafe.st/api/v1/tokenlist.json` (ETag + `Cache-Control` enabled; every `logoURI` points to a metadata-stripped `256x256` PNG verified on-chain to the token's creator or `CTOGovernor.currentOwner`). Every token page also provides a copyable Listing & Logo Submission Kit at `https://thesafe.st/token/<chain_id>/<address>/submit` with zero form auto-submitting.
