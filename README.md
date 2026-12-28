# TheSafe.st (SafeSuperToken v1 & v1.1 Monorepo)

TheSafe.st is an immutable, zero-admin EVM token launchpad and safety verification platform built around the **SafeSuperToken v1 and v1.1** smart contract architecture (v1 live in Open Beta on Base `8453` and Robinhood Chain `4663`; v1.1 contract suite and burn-to-claim migration ready for Base `8453` cutover).

> **Compliance & Security Scope:** Launches created through TheSafe.st are **rug-resistant** by verifiable on-chain design, never risk-free. On-chain invariants eliminate admin minting, upgrade rug paths, and LP drainage, while market volatility, liquidity depth, smart contract risk, and infrastructure risk remain.

## Repository Layout

- [packages/contracts/](packages/contracts/) : Solidity 0.8.26 / Foundry v1 and v1.1 smart contracts, deployment scripts, deterministic CREATE2 manifests (`deployments/{8453,4663,84532}.json`, `v1.1-<chainId>.json`, and `safest-v1.1-migration-<chainId>.json`), gas baseline (`.gas-snapshot`), and canonical exported ABIs (`abi/*.json`).
- [docs/](docs/) : Canonical SafeSuperToken whitepaper ([docs/WHITEPAPER.md](docs/WHITEPAPER.md)), external audit scope and `v1.0.0-rc1` freeze handoff ([docs/AUDIT_SCOPE.md](docs/AUDIT_SCOPE.md)), security researcher outreach kit ([docs/AUDIT_OUTREACH_TEMPLATE.md](docs/AUDIT_OUTREACH_TEMPLATE.md)), Base Mainnet (`8453`) / Robinhood Chain (`4663`) launch runbook ([docs/MAINNET_RUNBOOK.md](docs/MAINNET_RUNBOOK.md)), Genesis Community Token governance charter ([docs/GENESIS_TOKEN_CHARTER.md](docs/GENESIS_TOKEN_CHARTER.md)), `$SAFEST` v1 to v1.1 migration announcement draft ([docs/SAFEST_V1_1_MIGRATION_ANNOUNCEMENT.md](docs/SAFEST_V1_1_MIGRATION_ANNOUNCEMENT.md)), external scanner and wallet verifier guide ([docs/SCANNER_INTEGRATION.md](docs/SCANNER_INTEGRATION.md)), Solana SVM architecture blueprint ([docs/SOLANA_ARCHITECTURE.md](docs/SOLANA_ARCHITECTURE.md)), and Creator Social Attestation spec ([docs/SOCIAL_ATTESTATION_SPEC.md](docs/SOCIAL_ATTESTATION_SPEC.md)).
- [apps/api/](apps/api/) : Rust 2024 multi-chain event indexer and HTTP/SSE API built with Axum 0.8, Alloy 2.9, SeaORM 2.0 (PostgreSQL 16), and Valkey 7.2 pub/sub.
- [apps/web/](apps/web/) : Launchpad and Safety Verification Dashboard built with SvelteKit 3, Svelte 5 runes, TailwindCSS v4, DaisyUI v5, and Viem 2, configured for Cloudflare Workers with Static Assets via `cf` CLI (`cloudflare.config.ts`).
- [infrastructure/](infrastructure/) : Idempotent PostgreSQL 16 schema (`init-db.sql`) and multi-stage API container (`Dockerfile.api`).
- [fly.toml](fly.toml) : Fly.io deployment manifest for the always-on `safest-api` Rust indexer and HTTP/SSE service (`shared-cpu-1x`, 256MB, `iad`).
- [scripts/check-hygiene.sh](scripts/check-hygiene.sh) : Mechanical CI ratchet enforcing the 750-line file cap, line-1 workspace path headers, prose punctuation rules, and rug-resistant compliance wording.
- [scripts/check-live-health.sh](scripts/check-live-health.sh) : Synthetic uptime and readiness probe verifying `/health/ready`, all public frontend routes (`/`, `/launch`, `/whitepaper`, `/genesis`, `/audit`, `/verify`, and both live Genesis `$SAFEST` dashboards on `8453` and `4663`), the public security review archive (`/downloads/thesafest-audit-v1.0.0-rc1.tar.gz`), OpenAPI 3.1 schema (`/api/v1/verify/openapi.json`), and live on-chain RPC verification across Base Mainnet (`8453`), Robinhood Chain (`4663`), cross-chain sibling scan, and Base Sepolia staging (`84532`).
- [scripts/build-audit-bundle.sh](scripts/build-audit-bundle.sh) : Deterministic auditor handoff archive builder validating the `v1.0.0-rc1` contract freeze, capturing Foundry sizes/tests/coverage, and producing a SHA-256 verified `.tar.gz` bundle outside the repository (supports `--public` mode to omit internal runbook EOAs, strip personal preview URLs and tar usernames, and enforce a privacy gate for public download).
- [scripts/check-mainnet-readiness.sh](scripts/check-mainnet-readiness.sh) : Zero-broadcast pre-mainnet launch-readiness scorecard verifying contract freeze, repo hygiene, EIP-170 caps, Foundry tests, live staging health, and optional 2-chain Base (`8453`) / Robinhood (`4663`) CREATE2 parity dry-run.
- [scripts/predict-treasury-safe.sh](scripts/predict-treasury-safe.sh) : Read-only deterministic Safe v1.4.1 `PLATFORM_TREASURY` predictor verifying identical Safe proxy addresses across canonical `SafeProxyFactory` deployments on Base (`8453`) and Robinhood Chain (`4663`).
- [scripts/deploy-mainnet.sh](scripts/deploy-mainnet.sh) : Safe-by-default (`--dry-run`) mainnet deployment orchestrator validating `v1.0.0-rc1` freeze, Safe status, `BOOTSTRAPPER` ETH balance floors, and 8-contract Base (`8453`) / Robinhood (`4663`) CREATE2 parity; requires explicit `--broadcast` plus `--account`, `--ledger`, or `--trezor` for live broadcast and chains `verify-mainnet-deployment.sh`.
- [scripts/rehearse-genesis-fork.sh](scripts/rehearse-genesis-fork.sh) : Strictly local, zero-gas Base Mainnet (`8453`) fork rehearsal verifying canonical Safe v1.4.1 deployment, 8-singleton Arachnid CREATE2 deployment against live Base Uniswap V4, Genesis Token #1 (`TheSafest` / `$SAFEST`) launch, and direct ETH fee routing to the Safe multisig.
- [scripts/verify-mainnet-deployment.sh](scripts/verify-mainnet-deployment.sh) : Automated post-deploy verification script running all 5 on-chain `cast call` singleton assertions, Base (`8453`) / Robinhood (`4663`) CREATE2 manifest parity checks, and optional BaseScan v2 / Blockscout + Sourcify source verification.
- [scripts/verify-v1-1-deployment.sh](scripts/verify-v1-1-deployment.sh) : Automated post-deploy verification script for v1.1 singletons (`v1.1-<chainId>.json`) and the `$SAFEST` burn-to-claim migration suite (`safest-v1.1-migration-<chainId>.json`), running all on-chain `cast call` assertions and BaseScan v2 / Blockscout + Sourcify source verification across all 17 contracts.

## Live Production Open Beta & Staging Environments

- **Frontend (Cloudflare Workers Custom Domains):** [https://thesafe.st](https://thesafe.st) (and [https://www.thesafe.st](https://www.thesafe.st), mainnet-only network selectors for Base Mainnet `8453` and Robinhood Chain `4663`)
- **Launch Wizard & v1.1 Migration Portal:** [https://thesafe.st/launch](https://thesafe.st/launch) (one-screen instant launch with safe v1.1 defaults; new launches temporarily paused until v1.1 Base deploy goes live while existing v1 tokens trade normally) and [https://thesafe.st/migrate](https://thesafe.st/migrate) (permissionless 1:1 `$SAFEST` burn-to-claim portal)
- **Public Token List & Submission Kits:** [https://api.thesafe.st/api/v1/tokenlist.json](https://api.thesafe.st/api/v1/tokenlist.json) (Uniswap Token Lists JSON with metadata-stripped 256x256 PNGs) and per-token copyable listing kits at `/token/<chainId>/<address>/submit`
- **Public On-Chain Verifier Portal:** [https://thesafe.st/verify](https://thesafe.st/verify) (zero-DB Multicall3 sibling and invariant checker backed by open-CORS `GET /api/v1/verify/...` and OpenAPI 3.1 spec at `https://api.thesafe.st/api/v1/verify/openapi.json`)
- **Standalone Protocol Whitepaper, Genesis Charter & Open Security Review:** [https://thesafe.st/whitepaper](https://thesafe.st/whitepaper) (rendered from [docs/WHITEPAPER.md](docs/WHITEPAPER.md)), [https://thesafe.st/genesis](https://thesafe.st/genesis) (rendered from [docs/GENESIS_TOKEN_CHARTER.md](docs/GENESIS_TOKEN_CHARTER.md)), and [https://thesafe.st/audit](https://thesafe.st/audit) (rendered from [docs/AUDIT_SCOPE.md](docs/AUDIT_SCOPE.md) with a privacy-scrubbed public `v1.0.0-rc1` review bundle download and SHA-256 checksum)
- **Indexer & HTTP/SSE API (Fly.io `iad`, free Let's Encrypt TLS):** [https://api.thesafe.st/health](https://api.thesafe.st/health) (origin `thesafest-api.fly.dev`, strict CORS allowlist for `thesafe.st` and `www.thesafe.st`)
- **Managed Database:** Neon PostgreSQL 16 (`aws-us-east-1`, TLS `sslmode=require`)
- **Single-Instance SSE Mode:** `safest-api` automatically uses in-process Tokio broadcast channels when Valkey is omitted, keeping the production footprint to a single 256MB Fly Machine with zero external Redis cost.

## Live Mainnet Deployments: Base (`8453`) & Robinhood Chain (`4663`, `v1.0.0-rc1` Open Beta)

All 8 frozen `v1.0.0-rc1` protocol singletons are deployed live with byte-for-byte identical Arachnid CREATE2 addresses on **Base Mainnet (`8453`, block `75708375`)** and **Robinhood Chain (`4663`, block `147374779`)**, bound to the canonical 2-of-3 Safe v1.4.1 `PLATFORM_TREASURY` (`0xB789835b1346554b9704BB82a1AeB013FA67AAE7`; see [packages/contracts/deployments/8453.json](packages/contracts/deployments/8453.json) and [packages/contracts/deployments/4663.json](packages/contracts/deployments/4663.json)):

| Contract | Mainnet Address (`8453` == `4663`) | BaseScan (`8453`) | Blockscout (`4663`) |
| --- | --- | --- | --- |
| `TokenFactory` (Zero-Admin) | `0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1` | [BaseScan](https://basescan.org/address/0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1#code) |
| `SiblingRegistry` (Append-Only) | `0x936EF18c1B983689503d39d009CBD50F2b040c8a` | [BaseScan](https://basescan.org/address/0x936EF18c1B983689503d39d009CBD50F2b040c8a#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x936EF18c1B983689503d39d009CBD50F2b040c8a#code) |
| `SafeSuperHook` (`0x30CC`) | `0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC` | [BaseScan](https://basescan.org/address/0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC#code) |
| `TokenDeployer` | `0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a` | [BaseScan](https://basescan.org/address/0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a#code) |
| `CurveDeployer` | `0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15` | [BaseScan](https://basescan.org/address/0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15#code) |
| `AdapterDeployer` | `0x3Be0837e7f654c240d3D16b812898cAA99ad4E84` | [BaseScan](https://basescan.org/address/0x3Be0837e7f654c240d3D16b812898cAA99ad4E84#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x3Be0837e7f654c240d3D16b812898cAA99ad4E84#code) |
| `TreasuryDeployer` | `0xe35e55283005a49A709623C0b1888CDb17642BB2` | [BaseScan](https://basescan.org/address/0xe35e55283005a49A709623C0b1888CDb17642BB2#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0xe35e55283005a49A709623C0b1888CDb17642BB2#code) |
| `GovernanceDeployer` | `0xB842D7441063799bCA60B84D19bbdAF031E7EeE2` | [BaseScan](https://basescan.org/address/0xB842D7441063799bCA60B84D19bbdAF031E7EeE2#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0xB842D7441063799bCA60B84D19bbdAF031E7EeE2#code) |
| `PLATFORM_TREASURY` (Safe v1.4.1, 2-of-3) | `0xB789835b1346554b9704BB82a1AeB013FA67AAE7` | [BaseScan](https://basescan.org/address/0xB789835b1346554b9704BB82a1AeB013FA67AAE7) | [Blockscout](https://robinhoodchain.blockscout.com/address/0xB789835b1346554b9704BB82a1AeB013FA67AAE7) |

### Genesis Token #1: `TheSafest` (`$SAFEST`, Base `8453` & Robinhood Chain `4663`)

Launched as Token #1 with identical CREATE2 suite addresses (`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`) and identical parameters (`0 ETH` pure fair launch, `Standard` 3 ETH / 12 ETH Uniswap V4 curve, 7-day lockup, 1% / 1% ETH creator fees routed directly to `PLATFORM_TREASURY` Safe `0xB789835b1346554b9704BB82a1AeB013FA67AAE7`) on **Base Mainnet (`8453`, block `75717204`, tx [`0x017697e6...56f43ac`](https://basescan.org/tx/0x017697e680e5cddf15411156f30e644cb485af118d2f8df2c3d11bf3656f43ac))** and **Robinhood Chain (`4663`, block `147402688`, tx [`0xdfbc38be...cd6040a5`](https://robinhoodchain.blockscout.com/tx/0xdfbc38be37923a39219d8afa052486c68b900c78a4c4e47e450dcdbccd6040a5))**:

- **Live Dashboards:** [Base (`8453`)](https://thesafe.st/token/8453/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D) | [Robinhood Chain (`4663`)](https://thesafe.st/token/4663/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D)
- **Live Cross-Chain Verifier:** [https://thesafe.st/verify?chain=all&address=0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D](https://thesafe.st/verify?chain=all&address=0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D) (`GET https://api.thesafe.st/api/v1/verify/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`)
- **Verified 7-Contract Suite (`8453` == `4663`, BaseScan + Sourcify + Blockscout):**
  - `SafeSuperToken`: `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` ([BaseScan](https://basescan.org/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code))
  - `BondingCurve`: `0x17fBBF87B6025f002e45c524704878Fb84863ee6` ([BaseScan](https://basescan.org/address/0x17fBBF87B6025f002e45c524704878Fb84863ee6#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x17fBBF87B6025f002e45c524704878Fb84863ee6#code))
  - `UniswapV4Adapter`: `0x50b20A8a64ae744E0a163044B4ECC064DD3d3A72` ([BaseScan](https://basescan.org/address/0x50b20A8a64ae744E0a163044B4ECC064DD3d3A72#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x50b20A8a64ae744E0a163044B4ECC064DD3d3A72#code))
  - `FeeDisbursementContract`: `0x7Bc7A3240109ad4e71773A3A06Ba37e8C364de56` ([BaseScan](https://basescan.org/address/0x7Bc7A3240109ad4e71773A3A06Ba37e8C364de56#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x7Bc7A3240109ad4e71773A3A06Ba37e8C364de56#code))
  - `AutonomousTreasury`: `0x17A31a2222E586b8783E433C076742DaB12AA7a0` ([BaseScan](https://basescan.org/address/0x17A31a2222E586b8783E433C076742DaB12AA7a0#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x17A31a2222E586b8783E433C076742DaB12AA7a0#code))
  - `BoostVault`: `0xe37d422f2047f510B8BeDaC45F9133026F4AC462` ([BaseScan](https://basescan.org/address/0xe37d422f2047f510B8BeDaC45F9133026F4AC462#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0xe37d422f2047f510B8BeDaC45F9133026F4AC462#code))
  - `CTOGovernor`: `0x7670Eb994AF7D797B09dC5E0B4cC8CbbE54f0cf8` ([BaseScan](https://basescan.org/address/0x7670Eb994AF7D797B09dC5E0B4cC8CbbE54f0cf8#code) | [Blockscout](https://robinhoodchain.blockscout.com/address/0x7670Eb994AF7D797B09dC5E0B4cC8CbbE54f0cf8#code))

## Live Verified Staging Deployment: Base Sepolia (`84532`, `v1.0.0-rc1`)

All 8 frozen `v1.0.0-rc1` protocol singleton contracts are deployed at block `76494946` and verified (`Pass - Verified`) on both **BaseScan** and **Sourcify** (see [packages/contracts/deployments/84532.json](packages/contracts/deployments/84532.json)). The 5 stateless suite deployers share exact Arachnid CREATE2 addresses with Base Mainnet (`8453`) and Robinhood Chain (`4663`):

| Contract | Address | Explorer |
| --- | --- | --- |
| `TokenFactory` (Zero-Admin) | `0x5a01D9602F6387f870D19af430e1CB9faA013048` | [BaseScan](https://sepolia.basescan.org/address/0x5a01D9602F6387f870D19af430e1CB9faA013048#code) |
| `SiblingRegistry` (Append-Only) | `0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151` | [BaseScan](https://sepolia.basescan.org/address/0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151#code) |
| `SafeSuperHook` (`0x30CC`) | `0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC` | [BaseScan](https://sepolia.basescan.org/address/0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC#code) |
| `TokenDeployer` | `0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a` | [BaseScan](https://sepolia.basescan.org/address/0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a#code) |
| `CurveDeployer` | `0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15` | [BaseScan](https://sepolia.basescan.org/address/0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15#code) |
| `AdapterDeployer` | `0x3Be0837e7f654c240d3D16b812898cAA99ad4E84` | [BaseScan](https://sepolia.basescan.org/address/0x3Be0837e7f654c240d3D16b812898cAA99ad4E84#code) |
| `TreasuryDeployer` | `0xe35e55283005a49A709623C0b1888CDb17642BB2` | [BaseScan](https://sepolia.basescan.org/address/0xe35e55283005a49A709623C0b1888CDb17642BB2#code) |
| `GovernanceDeployer` | `0xB842D7441063799bCA60B84D19bbdAF031E7EeE2` | [BaseScan](https://sepolia.basescan.org/address/0xB842D7441063799bCA60B84D19bbdAF031E7EeE2#code) |

Staging Neon PostgreSQL and the `thesafest-api` indexer have been cleanly reset to block `76494946` so pre-mainnet testing exercises only the frozen `v1.0.0-rc1` bytecode (superseding the earlier pre-freeze Base Sepolia deployment at block `76276149`).

## Core Protocol Invariants (v1 Live & v1.1 Upgrade)

- **Fixed 1B Supply, Zero Mint:** Every `SafeSuperToken` mints `1,000,000,000` tokens once at construction with a direct `0.30%` burn on trades and zero mint authority.
- **Bonding Curve & Sealed Liquidity:** Curves graduate atomically into permanently sealed Uniswap V4 full-range NFT custody (via `SafeSuperHook`) or burned Uniswap V2 LP (`0x...dEaD` on Base). **v1 (live):** `5/6` (~83.3%) curve sale and `1/6` (~16.7%) LP (`1.5/6`, `3/12`, `6/24` ETH presets). **v1.1:** `50%` (`500M`) curve sale, `25%` (`250M`) permanently sealed LP, and `25%` (`250M`) atomic graduation burn (or permissionless `BurnToClaimMigration` vault reserve) with zero-discontinuity `R = V` presets (`6/6`, `12/12`, `24/24` ETH).
- **W1 Whale Wall, Opening Caps & 3% Spot Impact Cap:** Permanent `1.00%` max wallet cap, `0.50%` opening wallet cap, `0.25%` opening tx cap, one buy per wallet per block, and `3.00%` max single-trade spot price impact. Opening caps expire after 15 minutes in **v1** and persist via a one-way latch until **25% of the curve (`125M` tokens)** is sold in **v1.1**.
- **Bounded Linear Unlock Ramp, Velocity Lockup & TWAB Tenure:** Launcher-chosen 3 to 14 day hard lockup across at most 32 daily lot buckets with linear unlock and continuous TWAB tenure discount. **v1.1** adds velocity-scaled lockup extending rapid buy bursts linearly toward 14 days over a rolling 15-minute, 25M-token (2.5% supply) window without ever blocking buys or relocking matured lots.
- **Single-Chain v1.1 Launches & Permissionless Migration:** **v1.1** launches are single-chain only (Base `8453`) until an audited bridge exists, leaving v1 tokens on Base and Robinhood Chain untouched. `BurnToClaimMigration` enables 1:1 permissionless v1-to-v1.1 `$SAFEST` exchange unlocked immediately on claim with zero admin keys, zero off-chain snapshot, and zero deadline.
- **Autonomous Treasury (T1/T2/T3) & Keyless FDC:** Zero admin withdrawals. T2 pauses T1 treasury outflows for 1 hour on anomalous sell-volume spikes while spot trading is never paused.
- **Birthday Boost & CTO Governance:** 48-hour commit-reveal Holder Boost epochs (`keccak256(abi.encode(holder, epochId, salt))`), creator quarterly update qualifiers, 48-hour payout address timelocks, and 14-day TWAB community takeover governance.

## Security Audit Prep & Mainnet Readiness

- **Pre-Audit Scope & Findings:** [docs/AUDIT_SCOPE.md](docs/AUDIT_SCOPE.md) documents all 16 in-scope production contracts, 7 libraries, EIP-170 runtime bytecode sizes, 8 stateful Foundry invariants, 5 pre-audit security findings resolved with regression tests (`SecurityAuditFixes.t.sol`), and Slither static-analysis triage.
- **Mainnet Launch Runbook:** [docs/MAINNET_RUNBOOK.md](docs/MAINNET_RUNBOOK.md) details pre-flight audit and Safe multisig gates, verified non-broadcast dry-run gas budgets for Base Mainnet (`8453`) and Robinhood Chain (`4663`), BaseScan / Blockscout / Sourcify verification commands, and Fly.io + Cloudflare cutover steps.
- **Configured Production Networks:**
  - Base Mainnet (`8453`): RPC `https://mainnet.base.org` (override via `BASE_MAINNET_RPC_URL` / `PUBLIC_BASE_MAINNET_RPC_URL`), Explorer [https://basescan.org](https://basescan.org)
  - Robinhood Chain (`4663`): RPC `https://rpc.mainnet.chain.robinhood.com` (override via `ROBINHOOD_RPC_URL` / `PUBLIC_ROBINHOOD_RPC_URL`), Explorer [https://robinhoodchain.blockscout.com](https://robinhoodchain.blockscout.com)
  - Base Sepolia (`84532`, live staging): RPC `https://sepolia.base.org`, Explorer [https://sepolia.basescan.org](https://sepolia.basescan.org)

## Local Development Quickstart

### 1. Contracts (Foundry)

```bash
cd packages/contracts
sh scripts/install-deps.sh
forge test --no-match-path "test/fork/*"
# Re-export canonical ABI files after contract changes:
bash scripts/export-abis.sh
```

### 2. Database, Valkey & Rust Indexer API

```bash
# Start PostgreSQL 16 (port 5432) and Valkey 7.2 (host port 6380 by default)
docker compose up -d postgres valkey

# Configure and run the indexer + Axum API (port 8080)
cp apps/api/.env.example apps/api/.env
cargo run --bin safest-api
```

Key API routes:
- `GET /health` (liveness, loaded chains, active SSE count, and per-chain indexer health/lag)
- `GET /health/ready` (readiness gate: returns `503` if PostgreSQL is unreachable or any enabled indexer chain exceeds `INDEXER_STALE_SECONDS`)
- `GET /api/v1/verify/{chain_id}/{address}`, `GET /api/v1/verify/{address}`, and `GET /api/v1/verify/openapi.json` (public read-only, strictly on-chain Multicall3 sibling & invariant verification plus OpenAPI 3.1 schema with zero PostgreSQL reads, `Access-Control-Allow-Origin: *`, and `Cache-Control: public, max-age=15` for external scanners, wallets, and aggregators; see [docs/SCANNER_INTEGRATION.md](docs/SCANNER_INTEGRATION.md) and Whitepaper section 8.7)
- `GET /api/v1/chains`
- `GET /api/v1/launches` (supports `chain_id`, `venue`, `graduated`, `sort=recent|volume`, `limit`)
- `GET /api/v1/launches/{chain_id}/{token}` (returns indexed suite + live Multicall3 safety verification, FDC pending creator tokens, and live CTO proposals)
- `GET /api/v1/launches/{chain_id}/{token}/wallet/{address}` (free/sellable/locked balances, TWAB tenure, boost cohorts, and pull-fallback `pendingPayouts`)
- `GET /api/v1/launches/{chain_id}/{token}/{trades|liquidity|boost|governance}` (`trades` supports optional `trader` and `side=buy|sell` filters)
- `GET /api/v1/launches/{chain_id}/{token}/updates` and `POST /api/v1/launches/{chain_id}/{token}/updates` (structured §7.5 `CreatorUpdateV1` signed envelopes, privacy commitment mode, and on-chain `BoostVault.postUpdate(bytes32)` anchoring cross-reference)
- `GET/POST /api/v1/launches/{chain_id}/{token}/metadata`, `GET /api/v1/logos/{chain_id}/{token}.png` (alias `/logos/{chain_id}/{token}.png`), and `GET /api/v1/tokenlist.json` (alias `/tokenlist.json`): admin-free creator/CTO-signed logo and social publishing (256x256 metadata-stripped PNGs, monotonic Uniswap Token Lists JSON version bumps, public CORS, ETag/304, and cache headers)
- `GET/POST /api/v1/launches/{chain_id}/{token}/alerts/{address}`: opt-in EIP-191 signed unlock alerts delivered via XMTP (`scripts/xmtp-bridge.mjs` or `XMTP_CLI_BIN`, link-free anti-phishing messages only to opted-in wallets)
- `GET /api/v1/events/stream` (Server-Sent Events with 15s keep-alive and bounded global/per-IP connection caps)

API hardening & operational env vars (see [apps/api/.env.example](apps/api/.env.example)):
- `PUBLIC_API_BASE_URL` (default `https://api.thesafe.st`): public origin embedded in `tokenlist.json` `logoURI` entries
- `UNLOCK_ALERTS_ENABLED`, `UNLOCK_ALERT_POLL_SECONDS`, `XMTP_SENDER_ADDRESS`, `XMTP_BRIDGE_URL`, `XMTP_BRIDGE_SECRET`, `XMTP_CLI_BIN`: opt-in XMTP unlock alert worker configuration
- `RPC_CACHE_TTL_MS` (default `5000`): bounded TTL cache for Multicall3 launch telemetry and wallet reads, auto-invalidated on new indexed events
- `RATE_LIMIT_PER_MIN` (default `120`) and `RATE_LIMIT_BURST` (default `30`): per-IP token-bucket limiter returning `429` with `Retry-After` (`/health` and `/health/ready` exempt)
- `SSE_MAX_CONNECTIONS` (default `256`) and `SSE_MAX_PER_IP` (default `8`): RAII-enforced global and per-IP SSE stream caps
- `INDEXER_STALE_SECONDS` (default `120`): staleness threshold for `/health/ready`

Note: Base Sepolia's public RPC (`https://sepolia.base.org`) enforces a 200-block `eth_getLogs` range cap (`LOG_CHUNK_SIZE` defaults to `180`). Both the Rust API and SvelteKit frontend support multi-version manifest coexistence (`v1.1-<chainId>.json` alongside legacy `<chainId>.json`, cleanly skipping migration records such as `safest-v1.1-migration-<chainId>.json` for protocol loading), promoting the newest version as the primary launch factory while keeping legacy v1 suites indexed, verifiable via `/api/v1/verify`, and loadable on-chain. The Rust chain worker reuses a persistent HTTP provider pool and applies AIMD adaptive `eth_getLogs` chunk-size halving on RPC range rejections plus bounded exponential backoff with per-chain jitter on HTTP `429` / JSON-RPC `-32011` rate limits. Live token telemetry and wallet position endpoints batch their on-chain reads through canonical `Multicall3` (`0xcA11bde05977b3631167028862bE2a173976CA11`) for atomic single-block snapshots and low RPC request volume.

### 3. SvelteKit Frontend (`apps/web/`)

Features EIP-6963 multi-wallet discovery (selecting directly among MetaMask, Phantom, Rabby, or other installed wallets without `window.ethereum` collisions), one-screen instant launch UI with safe v1.1 defaults and optional customize drawer (`/launch`), permissionless 1:1 `$SAFEST` burn-to-claim migration portal (`/migrate`), admin-free per-token Listing & Logo Submission Kit (`/token/[chainId]/[address]/submit`), sell-panel unlock tracker with live countdown and opt-in XMTP unlock alerts toggle, live `TokenFactory.predictSuite()` CREATE2 address previews, EIP-7825 gas-cap protection on launch deployment, opening-phase and lockup sell guards, accessible inline SVG bonding-curve & trade spot-price chart, structured custom Solidity revert decoding, graduated Uniswap deep-link CTAs, 48-hour Birthday Boost commit-reveal UI, and full `ProtocolActionsPanel` controls (`FDC.collect`, `FDC.addSealedLiquidity`, `FDC.withdrawCreatorEth`, `AutonomousTreasury.executeTreasuryAction`, `AutonomousTreasury.pokeCircuitBreaker`, `BoostVault.postUpdate`, `BoostVault.claimVestedCreatorBonus`, `BoostVault.sweepExpiredEpoch`, pull-fallback `claimPendingPayout`, and `CTOGovernor` payout timelock queue/execute plus live community takeover proposal cards with inline Vote/Execute).

```bash
cd apps/web
pnpm install
cp .env.example .env
pnpm dev          # Local Vite dev server
pnpm check        # svelte-kit sync + svelte-check
pnpm test:unit    # Node native TypeScript unit tests (revert decoder, curve math, DEX links)
pnpm build        # Production Cloudflare Worker + Static Assets build
pnpm test:e2e     # Deterministic Playwright UI & mocked-API browser suite
pnpm run cf:build # Cloudflare cf CLI build using cloudflare.config.ts
```

### 4. Local Full-Lifecycle E2E Verification (Anvil + Postgres + Rust API + Playwright)

Run the self-contained local full-stack E2E harness (spawns an ephemeral Anvil node, etches local `Multicall3`, deploys and graduates a Micro V4 suite, executes a real V4 swap, triggers `FDC.collect`, warps +15 days to submit CTO Proposal #1, starts an isolated ephemeral Postgres container and `safest-api`, and runs Playwright assertions against the live stack before tearing everything down):

```bash
bash scripts/verify-full-lifecycle-e2e.sh
```

## Public Staging Deployment (Fly.io + Neon + Cloudflare `cf`)

### Backend API & Indexer (Fly.io + Neon Postgres)

```bash
# Set required runtime secrets (never commit or log credentials)
fly secrets set --app thesafest-api \
  DATABASE_URL="postgresql://<user>:<pass>@<neon-host>/safest_db?sslmode=require" \
  BASE_SEPOLIA_RPC_URL="https://<rpc-endpoint>"

# Deploy single always-on Machine (shared-cpu-1x, 256MB, iad)
fly deploy --app thesafest-api --ha=false
fly status --app thesafest-api
```

Note: `safest-api` redacts RPC URL paths, query parameters, and credentials in stdout/error logs, and uses `LOG_CHUNK_SIZE=950` in [fly.toml](fly.toml) for fast catch-up against dedicated RPC providers (use `LOG_CHUNK_SIZE=180` for public `https://sepolia.base.org`).

### Frontend (Cloudflare Workers via `cf` CLI)

```bash
cd apps/web
cf auth whoami
PUBLIC_API_URL=https://api.thesafe.st cf deploy --dry-run
PUBLIC_API_URL=https://api.thesafe.st cf deploy
```

## Verification & CI Pipeline

GitLab CI (`.gitlab-ci.yml`) runs five automated gates on every branch and merge request, plus a manual live-fork job and a scheduled live uptime monitor:
1. `hygiene`: `bash scripts/check-hygiene.sh`
2. `contracts:build-and-test`: `forge build --sizes` and `forge test --no-match-path "test/fork/*"`
3. `api:clippy-and-test`: `cargo clippy --all-targets -- -D warnings` and `cargo test`
4. `web:check-and-build`: `pnpm install --frozen-lockfile && pnpm check && pnpm test:unit && pnpm build`
5. `web:e2e-playwright`: `pnpm install --frozen-lockfile && pnpm build && pnpm test:e2e` (Chromium via `mcr.microsoft.com/playwright:v1.66.1-noble`)
6. `contracts:fork-base` (manual, or scheduled when `RUN_FORK=true`): full lifecycle fork validation against live Base Mainnet (`8453`, V2 + V4 graduation), live Robinhood Chain (`4663`, V4 + `ArbSys` opening caps), deployed Base Sepolia (`84532`) singletons, and 3-chain Arachnid CREATE2 address parity (`cd packages/contracts && BASE_MAINNET_RPC_URL=https://mainnet.base.org BASE_SEPOLIA_RPC_URL=https://sepolia.base.org ROBINHOOD_RPC_URL=https://rpc.mainnet.chain.robinhood.com forge test --match-path "test/fork/*"`).
7. `ops:health-monitor` (default on scheduled pipelines, manual on `main`): runs `bash scripts/check-live-health.sh` against live `https://thesafe.st` and `https://api.thesafe.st` to alert on API readiness, frontend availability, or on-chain verifier regressions.
