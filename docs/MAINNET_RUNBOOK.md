# TheSafe.st Mainnet Launch Runbook (Base `8453` & Robinhood Chain `4663`)

> **Zero-Broadcast Policy Until Approved:** Do NOT execute any `--broadcast` command in this runbook until every pre-flight gate in Section 1 is formally signed off and the final `PLATFORM_TREASURY` multisig address is confirmed by the project owner. All contracts are immutable and zero-admin; once deployed, constructor parameters (`PLATFORM_TREASURY`, `BOOTSTRAPPER`, and bytecode) are permanent.

---

## 1. Mandatory Pre-Flight Gates

Complete every item before broadcasting a single mainnet transaction:

- [ ] **Automated Launch-Readiness Scorecard, Fork Rehearsal & Auditor Bundle:** Run `bash scripts/check-mainnet-readiness.sh` (with final `PLATFORM_TREASURY` and `BOOTSTRAPPER` set for non-broadcast 2-chain CREATE2 parity verification), run `bash scripts/rehearse-genesis-fork.sh` (zero-gas local Anvil fork of live Base Mainnet proving Safe v1.4.1 deployment, 8-singleton CREATE2 deploy, Genesis `$SAFEST` launch, and direct ETH fee push to the Safe), and generate the external auditor archive with `bash scripts/build-audit-bundle.sh /tmp/thesafest-audit-v1.0.0-rc1`.
- [ ] **External Audit Sign-Off:** Independent audit of the frozen commit documented in [AUDIT_SCOPE.md](AUDIT_SCOPE.md) completed with all Critical, High, and Medium findings resolved and re-verified.
- [ ] **Green CI, Playwright QA & Live 3-Chain Fork Verification:** `hygiene`, `contracts:build-and-test`, `api:clippy-and-test`, `web:check-and-build` (including `pnpm test:unit`), `web:e2e-playwright`, local `bash scripts/verify-full-lifecycle-e2e.sh`, and live `contracts:fork-base` (covering `8453`, `4663`, and `84532`) all green on the exact release commit.
- [ ] **Final `PLATFORM_TREASURY` Multisig (Safe):**
  - Canonical Safe v1.4.1 singletons (`SafeL2` `0x29fcB43b46531BcA003ddC8FCB67FFE91900C762`, `SafeProxyFactory` `0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67`, `CompatibilityFallbackHandler` `0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99`) are verified deployed on **both** Base Mainnet (`8453`) and Robinhood Chain (`4663`).
  - Run `bash scripts/predict-treasury-safe.sh "<owner1>,<owner2>,<owner3>" 2` to simulate and confirm the **exact same deterministic Safe address** across Base (`8453`) and Robinhood Chain (`4663`) before spending any gas.
  - **Why identical treasury address matters:** `TokenFactory` and `SafeSuperHook` take `platformTreasury` as a constructor argument, which is hashed into the Arachnid CREATE2 initcode. Using the identical `PLATFORM_TREASURY` and `BOOTSTRAPPER` addresses on both chains guarantees **byte-for-byte identical protocol singleton addresses and identical child suite addresses** across Base (`8453`) and Robinhood Chain (`4663`).
  - Verify `PLATFORM_TREASURY` can accept plain ETH `call{gas: 20_000}("")` OR note that any gas-exceeding push automatically credits `pendingPayouts[PLATFORM_TREASURY]` for permissionless/treasury `claimPendingPayout()` withdrawal on `BondingCurve`, `SafeSuperHook`, and `UniswapV2Adapter`.
- [ ] **Dedicated `BOOTSTRAPPER` EOA:** Hardware wallet (`--ledger` / `--trezor`) or encrypted Foundry keystore (`cast wallet import`), NEVER a plaintext private key in `.env` or shell history. The `BOOTSTRAPPER` receives zero post-deploy privileges once `TokenFactory.bindHook()` executes inside `DeployProtocol.s.sol`.
- [ ] **Dedicated RPC Endpoints:** Provision production RPC URLs for Base Mainnet (`BASE_MAINNET_RPC_URL`) and Robinhood Chain (`ROBINHOOD_RPC_URL`) for both deployment and the Fly.io `thesafest-api` indexer, plus a BaseScan API key (`BASESCAN_API_KEY`).
- [ ] **Genesis Platform Community Token Charter & Config:** Ratify [GENESIS_TOKEN_CHARTER.md](GENESIS_TOKEN_CHARTER.md) (published live at [https://thesafe.st/genesis](https://thesafe.st/genesis)) and finalize the Genesis `SafeSuperToken` name, ticker, curve preset, lockup period (recommended 7-day default), creator fee rate (0 to 2% in ETH), and initial buy budget, clearly defining what TWAB holders govern (ecosystem growth, grants, candidate chain/roadmap priorities, SaaS utility perks) versus what remains permanently immutable (every launched token, bonding curve, sealed LP adapter, FDC, T1 treasury, and the buys-never-closed invariant).
- [ ] **External Scanner & Wallet Outreach:** Share [SCANNER_INTEGRATION.md](SCANNER_INTEGRATION.md) and the OpenAPI 3.1 schema (`https://api.thesafe.st/api/v1/verify/openapi.json`) with DexScreener, GoPlus, TokenSniffer, BaseScan, and Blockscout immediately after mainnet registry addresses are live.

---

## 2. Verified Non-Broadcast Dry-Run Gas & Funding Budget

Measured via live non-broadcast `forge script script/DeployProtocol.s.sol:DeployProtocol` simulations against live mainnet RPCs (covering all 8 Arachnid CREATE2 deployments plus `TokenFactory.bindHook`):

| Chain | Chain ID | Canonical V4 `PoolManager` | Canonical V4 `PositionManager` | Simulated Gas | Observed Max Fee | Simulated Cost | Recommended Deployer Funding |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: |
| **Base Mainnet** | `8453` | `0x498581fF718922c3f8e6A244956aF099B2652b2b` | `0x7C5f5A4bBd8fD63184577525326123B519429bDc` | `37,790,388` | `0.01065 gwei` | `~0.000403 ETH` | `0.01 ETH` |
| **Robinhood Chain** | `4663` | `0x8366a39CC670B4001A1121B8F6A443A643e40951` | `0x58daec3116aae6D93017bAAea7749052E8a04fA7` | `35,964,801` | `0.04006 gwei` | `~0.001441 ETH` | `0.02 ETH` |

Note: The 5 stateless zero-arg CREATE2 deployers below are invariant across every `PLATFORM_TREASURY` and `BOOTSTRAPPER` for the audited v1 bytecode. Individual Safe signer EOAs and the `BOOTSTRAPPER` EOA are kept offline in local operator notes/env vars (never committed to git):

- **Confirmed Deterministic `PLATFORM_TREASURY` (2-of-3 Safe v1.4.1, `saltNonce = 8453466301`):** `0xB789835b1346554b9704BB82a1AeB013FA67AAE7`
  - Signers: `<OWNER_1>,<OWNER_2>,<OWNER_3>` (threshold `2 of 3`; stored offline, reproduce via `bash scripts/predict-treasury-safe.sh "<OWNER_1>,<OWNER_2>,<OWNER_3>" 2`)
- **Dedicated `BOOTSTRAPPER` EOA:** `<BOOTSTRAPPER_EOA>` (fresh zero-nonce EOA or hardware wallet; receives zero post-deploy privileges after `bindHook`)
- **Verified Invariant Stateless Deployers (Base `8453` == Robinhood `4663` == Base Sepolia `84532`):**
  - `TokenDeployer`: `0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a`
  - `CurveDeployer`: `0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15`
  - `AdapterDeployer`: `0x3Be0837e7f654c240d3D16b812898cAA99ad4E84`
  - `TreasuryDeployer`: `0xe35e55283005a49A709623C0b1888CDb17642BB2`
  - `GovernanceDeployer`: `0xB842D7441063799bCA60B84D19bbdAF031E7EeE2`
- **Parameterized Singletons (`TokenFactory`, `SiblingRegistry`, `SafeSuperHook`):** Run `PLATFORM_TREASURY=0xB789835b1346554b9704BB82a1AeB013FA67AAE7 BOOTSTRAPPER=<BOOTSTRAPPER_EOA> bash scripts/check-mainnet-readiness.sh` prior to broadcast to verify byte-for-byte identical CREATE2 addresses across Base (`8453`) and Robinhood Chain (`4663`).

---

## 3. Step-by-Step Deployment Procedure

> **Automated Orchestrator:** `scripts/deploy-mainnet.sh` automates Sections 3 through 5 safely. It defaults to `--dry-run` (verifying `v1.0.0-rc1` freeze, Safe status, `BOOTSTRAPPER` funding, and byte-for-byte 8453/4663 CREATE2 parity without sending transactions) and requires explicit `--broadcast` plus `--account <keystore>`, `--ledger`, or `--trezor` to execute live broadcasts, then automatically runs `scripts/verify-mainnet-deployment.sh`.
>
> ```bash
> # 1. Zero-tx pre-flight and 2-chain CREATE2 parity simulation (safe default)
> PLATFORM_TREASURY="0xB789835b1346554b9704BB82a1AeB013FA67AAE7" \
> BOOTSTRAPPER="0x<FINAL_DEPLOYER_EOA_ADDRESS>" \
> bash scripts/deploy-mainnet.sh --dry-run
>
> # 2. Live broadcast + on-chain assertions + explorer verification (only after all gates pass)
> PLATFORM_TREASURY="0xB789835b1346554b9704BB82a1AeB013FA67AAE7" \
> BOOTSTRAPPER="0x<FINAL_DEPLOYER_EOA_ADDRESS>" \
> BASESCAN_API_KEY="<YOUR_BASESCAN_V2_API_KEY>" \
> bash scripts/deploy-mainnet.sh --broadcast --account safest-deployer --verify-sources
> ```

### Step 3.1: Final Parity Dry-Run (No Broadcast)

With the real `PLATFORM_TREASURY` and `BOOTSTRAPPER` set in your local shell session (do not commit them to `.env`), verify that both dry-runs output **identical addresses for all 8 contracts and `hookSalt`**:

```bash
cd packages/contracts
export PLATFORM_TREASURY="0x<FINAL_SAFE_MULTISIG_ADDRESS>"
export BOOTSTRAPPER="0x<FINAL_DEPLOYER_EOA_ADDRESS>"
export BASE_MAINNET_RPC_URL="https://<BASE_MAINNET_RPC>"
export ROBINHOOD_RPC_URL="https://rpc.mainnet.chain.robinhood.com"

# Dry-run Base Mainnet (8453)
WRITE_MANIFEST=false forge script script/DeployProtocol.s.sol:DeployProtocol \
  --rpc-url "$BASE_MAINNET_RPC_URL" \
  --sender "$BOOTSTRAPPER"

# Dry-run Robinhood Chain (4663)
WRITE_MANIFEST=false forge script script/DeployProtocol.s.sol:DeployProtocol \
  --rpc-url "$ROBINHOOD_RPC_URL" \
  --sender "$BOOTSTRAPPER"
```

Confirm byte-for-byte equality of `TokenFactory`, `SiblingRegistry`, `SafeSuperHook`, `hookSalt`, and all 5 deployers between the two dry-run logs before proceeding.

### Step 3.2: Broadcast Base Mainnet (`8453`)

```bash
cd packages/contracts
WRITE_MANIFEST=true forge script script/DeployProtocol.s.sol:DeployProtocol \
  --rpc-url "$BASE_MAINNET_RPC_URL" \
  --account safest-deployer \
  --sender "$BOOTSTRAPPER" \
  --broadcast \
  --slow
```

(Replace `--account safest-deployer` with `--ledger` or `--trezor` if using a hardware signer.) This writes `packages/contracts/deployments/8453.json`.

### Step 3.3: Broadcast Robinhood Chain (`4663`)

```bash
cd packages/contracts
WRITE_MANIFEST=true forge script script/DeployProtocol.s.sol:DeployProtocol \
  --rpc-url "$ROBINHOOD_RPC_URL" \
  --account safest-deployer \
  --sender "$BOOTSTRAPPER" \
  --broadcast \
  --slow
```

This writes `packages/contracts/deployments/4663.json`. Immediately compare `contracts` and `salts` between `deployments/8453.json` and `deployments/4663.json` and verify every address matches identically.

---

## 4. Source Code Verification

Verify all 8 deployed singletons on both explorers and Sourcify so users and auditors can independently inspect exact bytecode matches. You can execute Sections 4 and 5 automatically via:

```bash
# Run on-chain assertions + 8453/4663 parity + BaseScan/Blockscout/Sourcify verification
BASESCAN_API_KEY="<YOUR_BASESCAN_V2_API_KEY>" \
  bash scripts/verify-mainnet-deployment.sh --chain all --verify-sources
```

Or run the commands step-by-step below:

### 4.1 Base Mainnet (`8453`): BaseScan v2 & Sourcify

```bash
cd packages/contracts
export BASESCAN_API_KEY="<YOUR_BASESCAN_V2_API_KEY>"

# Stateless zero-arg deployers (repeat for each of the 5 deployers)
for spec in \
  "tokenDeployer:src/core/SuiteDeployers.sol:TokenDeployer" \
  "curveDeployer:src/core/SuiteDeployers.sol:CurveDeployer" \
  "adapterDeployer:src/core/SuiteDeployers.sol:AdapterDeployer" \
  "treasuryDeployer:src/core/SuiteDeployers.sol:TreasuryDeployer" \
  "governanceDeployer:src/core/SuiteDeployers.sol:GovernanceDeployer"; do
  key="${spec%%:*}"
  contract="${spec#*:}"
  addr=$(jq -r ".contracts.${key}" deployments/8453.json)
  forge verify-contract --chain-id 8453 --watch "$addr" "$contract" --etherscan-api-key "$BASESCAN_API_KEY"
  forge verify-contract --chain-id 8453 --verifier sourcify "$addr" "$contract"
done

# TokenFactory
FACTORY_ADDR=$(jq -r '.contracts.tokenFactory' deployments/8453.json)
FACTORY_ARGS=$(cast abi-encode "constructor(address,address,address,address,address,address,address)" \
  "$PLATFORM_TREASURY" \
  "$(jq -r '.contracts.tokenDeployer' deployments/8453.json)" \
  "$(jq -r '.contracts.curveDeployer' deployments/8453.json)" \
  "$(jq -r '.contracts.adapterDeployer' deployments/8453.json)" \
  "$(jq -r '.contracts.treasuryDeployer' deployments/8453.json)" \
  "$(jq -r '.contracts.governanceDeployer' deployments/8453.json)" \
  "$BOOTSTRAPPER")
forge verify-contract --chain-id 8453 --watch "$FACTORY_ADDR" src/core/TokenFactory.sol:TokenFactory \
  --constructor-args "$FACTORY_ARGS" --etherscan-api-key "$BASESCAN_API_KEY"
forge verify-contract --chain-id 8453 --verifier sourcify "$FACTORY_ADDR" src/core/TokenFactory.sol:TokenFactory \
  --constructor-args "$FACTORY_ARGS"

# SiblingRegistry (deployed by TokenFactory constructor)
REGISTRY_ADDR=$(jq -r '.contracts.siblingRegistry' deployments/8453.json)
REGISTRY_ARGS=$(cast abi-encode "constructor(address)" "$FACTORY_ADDR")
forge verify-contract --chain-id 8453 --watch "$REGISTRY_ADDR" src/core/SiblingRegistry.sol:SiblingRegistry \
  --constructor-args "$REGISTRY_ARGS" --etherscan-api-key "$BASESCAN_API_KEY"
forge verify-contract --chain-id 8453 --verifier sourcify "$REGISTRY_ADDR" src/core/SiblingRegistry.sol:SiblingRegistry \
  --constructor-args "$REGISTRY_ARGS"

# SafeSuperHook
HOOK_ADDR=$(jq -r '.contracts.safeSuperHook' deployments/8453.json)
HOOK_ARGS=$(cast abi-encode "constructor(address,address,address)" \
  "$REGISTRY_ADDR" "$PLATFORM_TREASURY" "0x0000000000000000000000000000000000000000")
forge verify-contract --chain-id 8453 --watch "$HOOK_ADDR" src/dex/SafeSuperHook.sol:SafeSuperHook \
  --constructor-args "$HOOK_ARGS" --etherscan-api-key "$BASESCAN_API_KEY"
forge verify-contract --chain-id 8453 --verifier sourcify "$HOOK_ADDR" src/dex/SafeSuperHook.sol:SafeSuperHook \
  --constructor-args "$HOOK_ARGS"
```

### 4.2 Robinhood Chain (`4663`): Blockscout & Sourcify

Run the exact same verification loop against chain `4663` using Blockscout (`https://robinhoodchain.blockscout.com/api/`) and Sourcify:

```bash
cd packages/contracts
RH_VERIFIER_URL="https://robinhoodchain.blockscout.com/api/"

for spec in \
  "tokenDeployer:src/core/SuiteDeployers.sol:TokenDeployer" \
  "curveDeployer:src/core/SuiteDeployers.sol:CurveDeployer" \
  "adapterDeployer:src/core/SuiteDeployers.sol:AdapterDeployer" \
  "treasuryDeployer:src/core/SuiteDeployers.sol:TreasuryDeployer" \
  "governanceDeployer:src/core/SuiteDeployers.sol:GovernanceDeployer"; do
  key="${spec%%:*}"
  contract="${spec#*:}"
  addr=$(jq -r ".contracts.${key}" deployments/4663.json)
  forge verify-contract --chain-id 4663 --verifier blockscout --verifier-url "$RH_VERIFIER_URL" --watch "$addr" "$contract"
  forge verify-contract --chain-id 4663 --verifier sourcify "$addr" "$contract"
done

# Verify TokenFactory, SiblingRegistry, and SafeSuperHook with identical constructor args
forge verify-contract --chain-id 4663 --verifier blockscout --verifier-url "$RH_VERIFIER_URL" --watch \
  "$FACTORY_ADDR" src/core/TokenFactory.sol:TokenFactory --constructor-args "$FACTORY_ARGS"
forge verify-contract --chain-id 4663 --verifier blockscout --verifier-url "$RH_VERIFIER_URL" --watch \
  "$REGISTRY_ADDR" src/core/SiblingRegistry.sol:SiblingRegistry --constructor-args "$REGISTRY_ARGS"
forge verify-contract --chain-id 4663 --verifier blockscout --verifier-url "$RH_VERIFIER_URL" --watch \
  "$HOOK_ADDR" src/dex/SafeSuperHook.sol:SafeSuperHook --constructor-args "$HOOK_ARGS"
```

---

## 5. On-Chain Post-Deploy Assertions

Run read-only `cast call` checks on both chains immediately after broadcast:

```bash
for rpc in "$BASE_MAINNET_RPC_URL" "$ROBINHOOD_RPC_URL"; do
  echo "=== Checking $rpc ==="
  cast call "$FACTORY_ADDR" "hook()(address)" --rpc-url "$rpc"
  cast call "$FACTORY_ADDR" "siblingRegistry()(address)" --rpc-url "$rpc"
  cast call "$FACTORY_ADDR" "platformTreasury()(address)" --rpc-url "$rpc"
  cast call "$REGISTRY_ADDR" "factory()(address)" --rpc-url "$rpc"
  cast call "$HOOK_ADDR" "siblingRegistry()(address)" --rpc-url "$rpc"
done
```

Expected results on both chains:
- `TokenFactory.hook()` equals `HOOK_ADDR` (non-zero; `bindHook` is permanently bricked).
- `TokenFactory.siblingRegistry()` equals `REGISTRY_ADDR`.
- `TokenFactory.platformTreasury()` equals `PLATFORM_TREASURY`.
- `SiblingRegistry.factory()` equals `FACTORY_ADDR`.
- `SafeSuperHook.siblingRegistry()` equals `REGISTRY_ADDR`.

---

## 6. Production Infrastructure Cutover

### 6.1 Commit Manifests & Re-Export ABIs

Commit `packages/contracts/deployments/8453.json` and `packages/contracts/deployments/4663.json` to `main` via merge request (never commit private keys or RPC URLs).

### 6.2 Fly.io Indexer & API (`thesafest-api`)

```bash
# Set production RPC secrets (redacted in logs)
fly secrets set --app thesafest-api \
  BASE_MAINNET_RPC_URL="https://<DEDICATED_BASE_MAINNET_RPC>" \
  ROBINHOOD_RPC_URL="https://rpc.mainnet.chain.robinhood.com"

# Deploy updated image embedding deployments/{8453,4663,84532}.json
fly deploy --app thesafest-api --ha=false

# Verify live health, readiness (DB + indexer lag), and loaded chain manifests
curl -fsS https://api.thesafe.st/health | jq .
curl -fsS https://api.thesafe.st/health/ready | jq .
curl -fsS https://api.thesafe.st/api/v1/chains | jq .
```

Production API operational defaults (`fly.toml` / env overrides):
- `RPC_CACHE_TTL_MS=5000`: 5s bounded Multicall3 cache (auto-invalidated on new indexed events)
- `RATE_LIMIT_PER_MIN=120` and `RATE_LIMIT_BURST=30`: per-IP API rate limiting (`429` + `Retry-After`)
- `SSE_MAX_CONNECTIONS=256` and `SSE_MAX_PER_IP=8`: global and per-IP SSE stream caps
- `INDEXER_STALE_SECONDS=120`: `/health/ready` staleness threshold returning `503` if any enabled chain stalls

### 6.3 Cloudflare Workers Frontend (`thesafest-web`)

Verify `cf auth whoami` is on the `degen-studio` profile before deploying:

```bash
cd apps/web
PUBLIC_API_URL="https://api.thesafe.st" \
PUBLIC_DEFAULT_CHAIN_ID="8453" \
PUBLIC_BASE_MAINNET_RPC_URL="https://<PUBLIC_OR_READ_BASE_RPC>" \
PUBLIC_ROBINHOOD_RPC_URL="https://rpc.mainnet.chain.robinhood.com" \
cf deploy --dry-run

# Deploy live once dry-run is clean
PUBLIC_API_URL="https://api.thesafe.st" \
PUBLIC_DEFAULT_CHAIN_ID="8453" \
PUBLIC_BASE_MAINNET_RPC_URL="https://<PUBLIC_OR_READ_BASE_RPC>" \
PUBLIC_ROBINHOOD_RPC_URL="https://rpc.mainnet.chain.robinhood.com" \
cf deploy
```

---

## 7. Post-Launch Smoke Test, Genesis Community Token & Rollback Notes

1. Open [https://thesafe.st/launch](https://thesafe.st/launch), switch wallet to Base (`8453`) and Robinhood Chain (`4663`), and verify deterministic `TokenFactory.predictSuite()` previews match across both chains.
2. **Launch the Genesis Platform Community Token (Token #1 on Base Mainnet `8453`):**
   - **Canonical charter:** Follow the ratified governance boundaries, launch parameters, and accountability cadence in [GENESIS_TOKEN_CHARTER.md](GENESIS_TOKEN_CHARTER.md).
   - **Eat-your-own-cooking invariant:** Launch TheSafe.st's own community and growth-governance token directly through the audited, immutable `TokenFactory` on Base Mainnet (`8453`) under the exact same `SafeSuperToken` rules as every third-party launch (fixed 1B supply, zero team pre-mint, 1% per-chain whale wall, 7-day lockup default, sealed Uniswap V4 LP, ETH-only creator fees, on-chain quarterly `BoostVault.postUpdate` cadence, and `CTOGovernor` TWAB accountability). Do **not** issue a separate looser-rule financing token.
   - **Single-chain governance anchor (v1):** Keep platform governance canonically anchored on Base Mainnet (`8453`) in v1 so voting never relies on cross-chain messaging or oracles. Any future sibling deployment on Robinhood Chain (`4663`) or Solana must be recorded via `SiblingRegistry` with clear per-chain scope.
   - **Governance boundary:** TWAB-weighted holders (14-day minimum holding age) govern additive platform surfaces only: ecosystem growth and audit/creator grants (funded from ecosystem/creator ETH inflows, never user token treasuries), candidate chain §8.0 eligibility prioritization, §7.5 SaaS marketing/attestation utility features and holder perks, and opt-in future factory versions. Governance has zero control over any deployed token, curve, sealed LP adapter, FDC, T1 treasury, fee cap, or the buys-never-closed invariant.
   - **Messaging & compliance:** Position the Genesis token around community governance, ecosystem growth, and platform utility. Never market it as risk-free, rug-proof, or a passive profit/dividend instrument.
   - **Live verification checklist:** Immediately after broadcasting the Genesis launch (`0 ETH` initial buy) and first public trade, confirm:
     - Indexer ingests `TokenLaunched` and `BuyExecuted` within 1 polling cycle (`<= 4s`).
     - SSE stream pushes the Genesis launch live to `/`.
     - `/token/8453/<address>` renders all safety badges, `Multicall3` telemetry, wallet lockup buckets, and BaseScan explorer links cleanly.
     - Execute and verify the first on-chain creator quarterly update (`BoostVault.postUpdate`) to demonstrate live Birthday Boost accountability.
3. **Immutability / Rollback Boundary:** Smart contracts are immutable and cannot be upgraded or paused. If a frontend or indexer issue occurs after cutover, roll back Fly.io (`fly releases --app thesafest-api` / `fly deploy --image ...`) or Cloudflare Workers (`cf` previous deployment) independently without affecting on-chain funds or trading.

---

## 8. Stage B: Base Mainnet (`8453`) v1.1 Factory & `$SAFEST` Burn-to-Claim Migration

> **Zero-Broadcast Policy Until Approved:** v1.1 launches strictly as a single-chain deployment on **Base Mainnet (`8453`)**. Existing v1 singletons and v1 `$SAFEST` pools on Base (`8453`) and Robinhood Chain (`4663`) are never modified and keep trading normally.

### Step 8.0: Pre-Broadcast Announcement Gate

Publish [docs/SAFEST_V1_1_MIGRATION_ANNOUNCEMENT.md](SAFEST_V1_1_MIGRATION_ANNOUNCEMENT.md) publicly (stating the curve upgrade reason, 1:1 permissionless burn-to-claim rules, zero admin keys, zero deadline, and pre-launch TWAB cutoff protection) before broadcasting Step 8.2.

### Step 8.1: Deploy v1.1 Protocol Singletons on Base Mainnet (`8453`)

Deploys all 9 v1.1 singletons (`TokenDeployer`, `CurveDeployer`, `AdapterDeployer`, `TreasuryDeployer`, `GovernanceDeployer`, `MigrationDeployer`, `TokenFactory`, zero-arg `SiblingRegistry`, and `SafeSuperHook`), binds the hook permanently, and writes `packages/contracts/deployments/v1.1-8453.json`:

```bash
cd packages/contracts
PLATFORM_TREASURY="0xB789835b1346554b9704BB82a1AeB013FA67AAE7" \
BOOTSTRAPPER="<BOOTSTRAPPER_EOA>" \
V1_SIBLING_REGISTRY="0x936EF18c1B983689503d39d009CBD50F2b040c8a" \
WRITE_MANIFEST=true \
forge script script/DeployProtocol.s.sol:DeployProtocol \
  --rpc-url "$BASE_MAINNET_RPC_URL" \
  --account safest-deployer \
  --sender "<BOOTSTRAPPER_EOA>" \
  --broadcast \
  --slow
```

### Step 8.2: Launch v1.1 `$SAFEST` & `BurnToClaimMigration` Vault (`8453`)

> **EIP-7825 Gas Multiplier Requirement (`--gas-estimate-multiplier 103`):** `launchMigrationSuite` atomically deploys all 7 child contracts plus `BurnToClaimMigration` in a single transaction (~15.8M simulated gas). Foundry's default 130% gas multiplier pads that estimate past the EIP-7825 per-transaction gas cap (`16,777,216`), causing immediate RPC rejection. Always pass `--gas-estimate-multiplier 103` on Base Mainnet.

```bash
cd packages/contracts
V11_TOKEN_FACTORY="$(jq -r '.contracts.tokenFactory' deployments/v1.1-8453.json)" \
CREATOR_PAYOUT="0xB789835b1346554b9704BB82a1AeB013FA67AAE7" \
V1_SAFEST="0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D" \
WRITE_MANIFEST=true \
forge script script/LaunchSafestMigration.s.sol:LaunchSafestMigration \
  --rpc-url "$BASE_MAINNET_RPC_URL" \
  --account safest-deployer \
  --sender "<BOOTSTRAPPER_EOA>" \
  --gas-estimate-multiplier 103 \
  --broadcast \
  --slow
```

This writes `packages/contracts/deployments/safest-v1.1-migration-8453.json`.

### Step 8.3: Post-Deploy Assertions & Source Verification (Single Command)

Run [scripts/verify-v1-1-deployment.sh](../scripts/verify-v1-1-deployment.sh) immediately after Steps 8.1 and 8.2. It verifies all on-chain `cast call` assertions (singleton wiring, `v1SiblingRegistry`, `BurnToClaimMigration` immutables and reserve accounting, `SiblingRegistry.isCurveForToken`, and `v11Token.totalSupply`) and verifies all 17 deployed contracts (9 v1.1 singletons, `BurnToClaimMigration`, and all 7 child suite contracts) on BaseScan v2 and Sourcify:

```bash
# Dry-run first to inspect every constructor arg and command without hitting explorers
bash scripts/verify-v1-1-deployment.sh --chain 8453 --verify-sources --dry-run

# Run live on-chain checks + BaseScan v2 & Sourcify source verification
BASESCAN_API_KEY="<YOUR_BASESCAN_V2_API_KEY>" \
  bash scripts/verify-v1-1-deployment.sh --chain 8453 --verify-sources
```

### Step 8.4: Post-Deploy API & Web Cutover

1. Commit `packages/contracts/deployments/v1.1-8453.json` and `packages/contracts/deployments/safest-v1.1-migration-8453.json`, and run `bash packages/contracts/scripts/export-abis.sh` if any ABI changed.
2. Deploy `thesafest-api` on Fly.io (`fly deploy --app thesafest-api --ha=false`): multi-version manifest loading indexes v1.1 alongside v1 automatically without disrupting existing v1 tokens.
3. Deploy `thesafest-web` via `cf deploy` with `--profile degen-studio` and the published `PUBLIC_V11_MIGRATION_VAULT` and `PUBLIC_V11_SAFEST_TOKEN` values so [https://thesafe.st/migrate](https://thesafe.st/migrate) enables live 1:1 burn-to-claim migration. Keep `LAUNCHES_PAUSED` set until Lane explicitly approves reopening `/launch`.
4. Confirm `bash scripts/check-live-health.sh` passes all probes and inspect `/migrate` and the new v1.1 `$SAFEST` token page live.
