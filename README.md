# TheSafe.st (SafeSuperToken v1 Monorepo)

TheSafe.st is an immutable, zero-admin EVM token launchpad and safety verification platform built around the **SafeSuperToken v1** smart contract architecture.

> **Compliance & Security Scope:** Launches created through TheSafe.st are **rug-resistant** by verifiable on-chain design, never risk-free. On-chain invariants eliminate admin minting, upgrade rug paths, and LP drainage, while market volatility, liquidity depth, smart contract risk, and infrastructure risk remain.

## Repository Layout

- [packages/contracts/](packages/contracts/) : Solidity 0.8.26 / Foundry v1 smart contracts, deployment scripts, deterministic CREATE2 manifests (`deployments/84532.json`), gas baseline (`.gas-snapshot`), and canonical exported ABIs (`abi/*.json`).
- [docs/](docs/) : External audit scope and pre-audit report ([docs/AUDIT_SCOPE.md](docs/AUDIT_SCOPE.md)) and Base Mainnet (`8453`) / Robinhood Chain (`4663`) launch runbook ([docs/MAINNET_RUNBOOK.md](docs/MAINNET_RUNBOOK.md)).
- [apps/api/](apps/api/) : Rust 2024 multi-chain event indexer and HTTP/SSE API built with Axum 0.8, Alloy 2.9, SeaORM 2.0 (PostgreSQL 16), and Valkey 7.2 pub/sub.
- [apps/web/](apps/web/) : Launchpad and Safety Verification Dashboard built with SvelteKit 3, Svelte 5 runes, TailwindCSS v4, DaisyUI v5, and Viem 2, configured for Cloudflare Workers with Static Assets via `cf` CLI (`cloudflare.config.ts`).
- [infrastructure/](infrastructure/) : Idempotent PostgreSQL 16 schema (`init-db.sql`) and multi-stage API container (`Dockerfile.api`).
- [fly.toml](fly.toml) : Fly.io deployment manifest for the always-on `safest-api` Rust indexer and HTTP/SSE service (`shared-cpu-1x`, 256MB, `iad`).
- [scripts/check-hygiene.sh](scripts/check-hygiene.sh) : Mechanical CI ratchet enforcing the 750-line file cap, line-1 workspace path headers, prose punctuation rules, and rug-resistant compliance wording.

## Live Public Staging Environment

- **Frontend (Cloudflare Workers Custom Domains):** [https://thesafe.st](https://thesafe.st) (also [https://www.thesafe.st](https://www.thesafe.st) and preview [https://thesafest-web.flyingmongoose.workers.dev](https://thesafest-web.flyingmongoose.workers.dev))
- **Live STGEN Dashboard:** [https://thesafe.st/token/84532/0x277519005Bd20f57686C081C8f6D2bc87a64fC7a](https://thesafe.st/token/84532/0x277519005Bd20f57686C081C8f6D2bc87a64fC7a)
- **Indexer & HTTP/SSE API (Fly.io `iad`, free Let's Encrypt TLS):** [https://api.thesafe.st/health](https://api.thesafe.st/health) (origin `thesafest-api.fly.dev`, strict CORS allowlist for `thesafe.st`, `www.thesafe.st`, and `thesafest-web.flyingmongoose.workers.dev`)
- **Managed Database:** Neon PostgreSQL 16 (`aws-us-east-1`, TLS `sslmode=require`)
- **Single-Instance SSE Mode:** `safest-api` automatically uses in-process Tokio broadcast channels when Valkey is omitted, keeping staging footprint to a single 256MB Fly Machine with zero external Redis cost.

## Live Verified Deployment: Base Sepolia (`84532`)

All 8 v1 protocol singleton contracts are deployed at block `76276149` and verified (`Pass - Verified`) on both **BaseScan** and **Sourcify** (see [packages/contracts/deployments/84532.json](packages/contracts/deployments/84532.json)):

| Contract | Address | Explorer |
| --- | --- | --- |
| `TokenFactory` (Zero-Admin) | `0x3369A8109B6c3A660271176EE621f04634372564` | [BaseScan](https://sepolia.basescan.org/address/0x3369A8109B6c3A660271176EE621f04634372564#code) |
| `SiblingRegistry` (Append-Only) | `0xDC68Dd14A7eF50d46338a672d49427AAFa51B619` | [BaseScan](https://sepolia.basescan.org/address/0xDC68Dd14A7eF50d46338a672d49427AAFa51B619#code) |
| `SafeSuperHook` (`0x30CC`) | `0xdA81225c404b2232036984693c65bcc7eaE7f0cC` | [BaseScan](https://sepolia.basescan.org/address/0xdA81225c404b2232036984693c65bcc7eaE7f0cC#code) |
| `TokenDeployer` | `0xe3158303B804108D5EB11A9c51C6dDb1618400aB` | [BaseScan](https://sepolia.basescan.org/address/0xe3158303B804108D5EB11A9c51C6dDb1618400aB#code) |
| `CurveDeployer` | `0x4Ed5b000f2261DC3bC4F9045fbfdBf21874Fb4e6` | [BaseScan](https://sepolia.basescan.org/address/0x4Ed5b000f2261DC3bC4F9045fbfdBf21874Fb4e6#code) |
| `AdapterDeployer` | `0xf1AB37CEa3c510d8e7CcAd8F67e287b47Ea809fE` | [BaseScan](https://sepolia.basescan.org/address/0xf1AB37CEa3c510d8e7CcAd8F67e287b47Ea809fE#code) |
| `TreasuryDeployer` | `0x4099bD39A30D1Ef29cF6Fa21D6E4873D146a154a` | [BaseScan](https://sepolia.basescan.org/address/0x4099bD39A30D1Ef29cF6Fa21D6E4873D146a154a#code) |
| `GovernanceDeployer` | `0x14d4Dc7c0227eb13040c72d4ffB99A2F4b4d851a` | [BaseScan](https://sepolia.basescan.org/address/0x14d4Dc7c0227eb13040c72d4ffB99A2F4b4d851a#code) |

### Live Genesis Suite `#0`: SafeTest Genesis (`STGEN`)

Launched end-to-end through the SvelteKit `/launch` UI via MetaMask on Base Sepolia (`84532`) with `Micro` (`6 ETH`) preset, 3-day lockup ramp, `1.00%`/`1.00%` creator fees, and `Uniswap V4` graduation venue (`launchId`: `0xe9c5bf5563c4808dd5cce7cbb9ca9652c773b853653b749696572d0902b8903c`, block `76433501`):

| Suite Contract | Address | Explorer |
| --- | --- | --- |
| `SafeSuperToken` (`STGEN`) | `0x277519005Bd20f57686C081C8f6D2bc87a64fC7a` | [BaseScan](https://sepolia.basescan.org/address/0x277519005Bd20f57686C081C8f6D2bc87a64fC7a) |
| `BondingCurve` | `0xa4703a291Ef9dEA6c8BA27833649ed723c4b5b55` | [BaseScan](https://sepolia.basescan.org/address/0xa4703a291Ef9dEA6c8BA27833649ed723c4b5b55) |
| `UniswapV4Adapter` | `0x4D4aC6BD3532d184B177C0C34ccec316170baB17` | [BaseScan](https://sepolia.basescan.org/address/0x4D4aC6BD3532d184B177C0C34ccec316170baB17) |
| `FeeDisbursementContract` (FDC) | `0xf03566CfC83D85d6329119Bb9E0528bA1C3756Bd` | [BaseScan](https://sepolia.basescan.org/address/0xf03566CfC83D85d6329119Bb9E0528bA1C3756Bd) |
| `AutonomousTreasury` (T1) | `0x333AE31478Bc2ba77932C3BEC869b62BF18A4826` | [BaseScan](https://sepolia.basescan.org/address/0x333AE31478Bc2ba77932C3BEC869b62BF18A4826) |
| `BoostVault` | `0x7b259FeBa4634f2Cd6840e8B449Ee60F069AB1b7` | [BaseScan](https://sepolia.basescan.org/address/0x7b259FeBa4634f2Cd6840e8B449Ee60F069AB1b7) |
| `CTOGovernor` | `0xD5f34D44a00cC92c4fCAfA3c73E83Daa8683c26B` | [BaseScan](https://sepolia.basescan.org/address/0xD5f34D44a00cC92c4fCAfA3c73E83Daa8683c26B) |

Verified live Base Sepolia transactions:
- Genesis launch + `0.002 ETH` atomic initial buy: [`0x7839f761...`](https://sepolia.basescan.org/tx/0x7839f761253a98893026fcfc761cb317d559106439fd5e4af523efc79ecfe88a)
- Follow-up `0.002 ETH` bonding curve buy: [`0x847e8001...`](https://sepolia.basescan.org/tx/0x847e800142d9534742fec89246db3c32388d4bac32fe707260d49701a311a7a4)
- `BoostVault.postUpdate("SafeTest Genesis v1 live on Base Sepolia")`: [`0xffa287ca...`](https://sepolia.basescan.org/tx/0xffa287caa70ae200ebe36c18115bad5ca4fecdb7e1eaf2afa8a9c8bcbee3e39e)
- `CTOGovernor.queuePayoutAddress` (48-hour timelock): [`0x4bf42ca4...`](https://sepolia.basescan.org/tx/0x4bf42ca42447b51c2e503d17741fb2c48bf242ef2eebc5e041037285a5b322ae)

## Core Protocol Invariants

- **Fixed 1B Supply, Zero Mint:** Every `SafeSuperToken` mints `1,000,000,000` tokens once at construction with a direct `0.30%` burn on trades and zero mint authority.
- **Sealed Liquidity:** Bonding curves graduate atomically to a permanently sealed Uniswap V4 full-range NFT position (via `SafeSuperHook`) or burned Uniswap V2 LP (`0x...dEaD` on chains where V2 is configured).
- **W1 Whale Wall & 3% Spot Impact Cap:** Permanent `1.00%` max wallet cap (with `0.50%` wallet / `0.25%` tx caps during the opening 15 minutes) and `3.00%` max single-trade spot price impact.
- **Bounded Linear Unlock Ramp & TWAB Tenure:** Launcher-chosen 3 to 14 day hard lockup across at most 32 daily lot buckets with linear unlock and continuous TWAB tenure discount.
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
- `GET /health`
- `GET /api/v1/chains`
- `GET /api/v1/launches` (supports `chain_id`, `venue`, `graduated`, `sort=recent|volume`, `limit`)
- `GET /api/v1/launches/{chain_id}/{token}` (returns indexed suite + live RPC safety verification & telemetry)
- `GET /api/v1/launches/{chain_id}/{token}/wallet/{address}` (free/sellable/locked balances, TWAB tenure, boost cohorts)
- `GET /api/v1/launches/{chain_id}/{token}/{trades|liquidity|boost|governance}`
- `GET /api/v1/events/stream` (Server-Sent Events with 15s keep-alive)

Note: Base Sepolia's public RPC (`https://sepolia.base.org`) enforces a 200-block `eth_getLogs` range cap (`LOG_CHUNK_SIZE` defaults to `180`). Live token telemetry and wallet position endpoints batch their on-chain reads through canonical `Multicall3` (`0xcA11bde05977b3631167028862bE2a173976CA11`) for atomic single-block snapshots and low RPC request volume.

### 3. SvelteKit Frontend (`apps/web/`)

Features EIP-6963 multi-wallet discovery (selecting directly among MetaMask, Phantom, Rabby, or other installed wallets without `window.ethereum` collisions), live `TokenFactory.predictSuite()` CREATE2 address previews, EIP-7825 gas-cap protection on launch deployment, opening-phase and lockup sell guards, 48-hour Birthday Boost commit-reveal UI, and full `ProtocolActionsPanel` controls (`FDC.collect`, `FDC.addSealedLiquidity`, `FDC.withdrawCreatorEth`, `AutonomousTreasury.executeTreasuryAction`, `AutonomousTreasury.pokeCircuitBreaker`, `BoostVault.postUpdate`, `BoostVault.claimVestedCreatorBonus`, `BoostVault.sweepExpiredEpoch`, and `CTOGovernor` payout timelock queue/execute plus community takeover propose/vote/execute).

```bash
cd apps/web
pnpm install
cp .env.example .env
pnpm dev          # Local Vite dev server
pnpm check        # svelte-kit sync + svelte-check
pnpm build        # Production Cloudflare Worker + Static Assets build
pnpm run cf:build # Cloudflare cf CLI build using cloudflare.config.ts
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

GitLab CI (`.gitlab-ci.yml`) runs four automated gates on every branch and merge request, plus a manual live-fork job:
1. `hygiene`: `bash scripts/check-hygiene.sh`
2. `contracts:build-and-test`: `forge build --sizes` and `forge test --no-match-path "test/fork/*"`
3. `api:clippy-and-test`: `cargo clippy --all-targets -- -D warnings` and `cargo test`
4. `web:check-and-build`: `pnpm install --frozen-lockfile && pnpm check && pnpm build`
5. `contracts:fork-base` (manual): full lifecycle fork validation against live Base Mainnet (`8453`, V2 + V4 graduation), live Robinhood Chain (`4663`, V4 + `ArbSys` opening caps), deployed Base Sepolia (`84532`) singletons, and 3-chain Arachnid CREATE2 address parity (`cd packages/contracts && BASE_MAINNET_RPC_URL=https://mainnet.base.org BASE_SEPOLIA_RPC_URL=https://sepolia.base.org ROBINHOOD_RPC_URL=https://rpc.mainnet.chain.robinhood.com forge test --match-path "test/fork/*"`).
