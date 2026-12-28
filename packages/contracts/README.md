# TheSafe.st SafeSuperToken v1 & v1.1 (EVM Core Contracts)

Immutable, rug-resistant EVM smart contracts implementing **TheSafe.st: SafeSuperToken Whitepaper (v1 & v1.1)** in Foundry (`solc 0.8.26`, `evm_version = "cancun"`, `via_ir = true`), with v1 live in Open Beta across **Base Mainnet (`8453`)** and **Robinhood Chain (`4663`)** and v1.1 prepared for single-chain deployment on **Base Mainnet (`8453`)**.

> **Important Notice on Scope and Risk:** TheSafe.st contracts are engineered to be **rug-resistant** against technical rug vectors (post-launch minting, LP withdrawal, admin fee tampering, sudden liquidity pulls, flash-loan governance attacks, and direct-transfer exploits). No smart contract system eliminates market risk, price volatility, Sybil multi-wallet coordination, or creator abandonment; tokens launched on this protocol are **never** risk-free.

## Architecture Overview

Every token launch deploys a 7-contract immutable suite through stateless, zero-argument `CREATE2` deployers coordinated by `TokenFactory`, anchored to the protocol-wide `SiblingRegistry` and the chain-singleton Uniswap V4 `SafeSuperHook`. In v1.1, a sixth stateless deployer (`MigrationDeployer`) enables `TokenFactory.launchMigrationSuite` to deploy an optional immutable `BurnToClaimMigration` vault atomically alongside a migration suite (such as v1.1 `$SAFEST`).

| Layer | Contract | Role |
| --- | --- | --- |
| Core | `src/core/TokenFactory.sol` | Zero-admin factory reading admitted chains strictly from `ChainConfigLib`, predicting and deploying deterministic suites (`launchToken` and v1.1 `launchMigrationSuite`), registering launches in `SiblingRegistry`. |
| Core | `src/core/SuiteDeployers.sol` | Six stateless, zero-argument `CREATE2` deployers (`TokenDeployer`, `CurveDeployer`, `AdapterDeployer`, `TreasuryDeployer`, `GovernanceDeployer`, and v1.1 `MigrationDeployer`) using caller-scoped salts so every contract stays under the 24,576-byte EIP-170 cap with zero squatting risk. |
| Core | `src/core/SiblingRegistry.sol` | Append-only, factory-only, zero-admin launch registry supporting dashboard discovery, hook pool authorization, and EIP-712 deployer-signed cross-chain external sibling attestations. |
| Core | `src/core/SafeSuperToken.sol` | Fixed-supply (`1,000,000,000e18`, zero post-launch mint) ERC-20 enforcing opening-phase caps (one-way 25% curve-sold latch in v1.1), permanent `1%` W1 whale wall, 3 to 14 day hard lock with v1.1 velocity-scaled lockup + tenure-shortened linear unlock ramp, bounded 32-bucket lot storage, `O(1)` `freeBalance`, 13-slot Boost cohort ring, section 8.5 direct-transfer protection, and V2 fallback token-fee escrow (zero swaps inside `_update`). |
| Core | `src/core/BondingCurve.sol` | Constant-product virtual AMM with exact zero-discontinuity atomic graduation into Uniswap V4 or V2. **v1.1:** `50%` (`500M`) curve sale, `25%` (`250M`) sealed LP, `25%` (`250M`) atomic graduation burn (or migration vault reserve), `R = V` presets (Micro `6/6 ETH`, Standard `12/12 ETH`, Deep `24/24 ETH`). **v1 (live legacy):** `5/6` curve sale, `1/6` LP, `1:4` presets (`1.5/6`, `3/12`, `6/24 ETH`). |
| Core (v1.1) | `src/core/BurnToClaimMigration.sol` | Zero-admin, no-deadline, permissionless 1:1 burn-to-claim vault (burns v1 `$SAFEST` to `0x...dEaD`, transfers unlocked v1.1 `$SAFEST` 1:1). Strictly funded from the 25% graduation burn reserve (`250M` max; never touches curve or sealed LP) with an on-chain pre-launch cutoff cap preventing post-launch arbitrage. |
| DEX | `src/dex/SafeSuperHook.sol` | Chain-singleton Uniswap V4 hook (flags `0x30CC`) performing native-ETH fee capture, direct `0.30%` token burns, permanent `3%` spot price-impact cap, `0.0001 ETH` dust floor, 64-slot ring-buffer TWAP oracle, and rolling 1h/24h sell-volume tracking. |
| DEX | `src/dex/UniswapV4Adapter.sol` | Single-position, permanently sealed V4 NFT custody adapter. Exposes ONLY `deposit`, `position`, `claimFees` (FDC only), and deposit-only `addLiquidity` (FDC only). Zero withdrawal, transfer, rescue, reposition, admin, or pause functions. |
| DEX | `src/dex/UniswapV2Adapter.sol` | Fallback V2 adapter sealing liquidity via direct same-tx LP burn to `0x...dEaD`, permissionless `claimEscrowedFees(minEthOut > 0)`, and deposit-only `addLiquidity` burning newly minted LP straight to `0x...dEaD`. |
| Treasury | `src/treasury/FeeDisbursementContract.sol` | Keyless POL and fee router enforcing the 6-month Creator Fee Window taper (`6000, 5000, 4000, 3000, 2000, 1000 -> 0 bps`), ETH-only pull creator payouts, and permissionless `addSealedLiquidity` (`>= 0.05 ETH`, `<= 5%` TWAP band). |
| Treasury | `src/treasury/AutonomousTreasury.sol` | Keyless T1 single forfeit destination, T2 1-hour circuit breaker (`> 3x` 24h hourly average AND `>= 1 ETH` 1h sell volume; pauses T1 outflows ONLY, never pauses trading), and permissionless post-graduation T3 (`50%` buyback-burn + `50%` sealed LP via FDC, `>= 0.05 ETH`, `1h` cooldown, `<= 5%` TWAP band). |
| Treasury | `src/treasury/BoostVault.sol` | Pre-funded ETH vault with strict pool separation: Holder Birthday Boost (monthly cohorts, `+365d` 48h window, commit hours `0..42`, reveal `>= 2` blocks before hour `48`, epoch-snapshot pro-rata solvency, cohort sell forfeit to T1) and Creator Quarterly Bonus (`3` spaced `postUpdate` `>= 7d` apart + active LP, `+5/+10/+15/+18 bps` windows respecting the `2 bps` T1 floor, `30d` linear vest, missed-quarter forfeit to T1 and Veteran pause). |
| Governance | `src/governance/CTOGovernor.sol` | Minimal governance: owner's sole on-chain power is queuing `creatorPayoutAddress` behind a `48h` timelock (plus `postUpdate`). Community takeover votes require `14d` min holding age, `0.5%` TWAB proposal threshold, `10%` circulating quorum, `> 50%` approval, and `7d` voting period, cancelling any pending outgoing payout timelock on execution. |

## Frozen Protocol Parameters

- **Supply:** `1,000,000,000e18` fixed at launch; zero post-launch minting. Single-chain launch scope in **v1.1** (Base `8453`) until an audited bridge exists; existing **v1** tokens on Base (`8453`) and Robinhood Chain (`4663`) remain untouched.
- **Curve Presets & Supply Split (`V_eth / R_target`):**
  - **v1.1:** Micro `6 / 6 ETH`, Standard `12 / 12 ETH` (default), Deep `24 / 24 ETH` (`R = V`, exact zero-discontinuity exit price `4 * V / S`). Supply split: `50%` (`500M`) curve sale, `25%` (`250M`) permanently sealed LP, `25%` (`250M`) atomic graduation burn (or bounded `BurnToClaimMigration` reserve on migration suites).
  - **v1 (live legacy):** Micro `1.5 / 6 ETH`, Standard `3 / 12 ETH`, Deep `6 / 24 ETH` (`5/6` curve sale, `1/6` LP migration, `1/24` virtual token pad).
- **Opening Phase:** `0.50%` wallet cap (then `1.00%` permanent W1 whale wall), `0.25%` tx cap, chain-tuned per-block cap (`0.50%` Base, `0.15%` Robinhood Chain via `ArbSys(0x64)`), `1` buy/wallet/block. Persists via a one-way on-chain latch until **25% of the curve (`125M` tokens)** is sold in **v1.1** (replaces v1's fixed `15 minutes` timer).
- **Trade Protections:** `3%` (`300 bps`) permanent single-trade spot price-impact cap, `0.0001 ETH` dust floor, mandatory `minOut > 0`, buys never paused or blocked.
- **Fees (Trade):** Platform `20 bps` ETH (`15` Platform + `5` T1 normally; Creator Boost windows draw up to `18 bps` while preserving the permanent `2 bps` T1 floor), POL `30 bps` ETH, Holder Boost `10 bps` ETH, Creator F1 `0..200 bps` ETH (default `100 bps`), Burn F2 `30 bps` direct token burn.
- **Lockup, Velocity Scaling & Ramp:** `3..14 days` base hard lock (default `7 days`). **v1.1** adds velocity-scaled lockup extending each new buy lot linearly from `lockupPeriod` toward `14 days` over a rolling linearly decaying `15 minute` buy-volume window (`25,000,000` token saturation, 2.5% of supply / 5% of curve; buys never blocked, matured lots never relock). Continuous linear unlock ramp `0% -> 100%` over the second `lockupPeriod`, shortened linearly up to `50%` by TWAB tenure (`tenure >= 2 * lockupPeriod`), proportional tenure reset on partial trims, max `32` daily buckets/wallet, max `16` buckets/sell, unlocked P2P carries unlocked status into `freeBalance`.

## Admitted Chains (`ChainConfigLib`)

Chain admission is hard-coded on `block.chainid` with zero admin override:

- **Base Mainnet (`8453`):** V4 `PoolManager` `0x498581fF718922c3f8e6A244956aF099B2652b2b`, V4 `PositionManager` `0x7C5f5A4bBd8fD63184577525326123B519429bDc`, V2 Factory `0x8909Dc15e40173Ff4699343b6eB8132c65e18eC6`, V2 Router `0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24`, WETH `0x4200000000000000000000000000000000000006`, `50 bps` per-block opening cap.
- **Robinhood Chain (`4663`):** V4 `PoolManager` `0x8366a39CC670B4001A1121B8F6A443A643e40951`, V4 `PositionManager` `0x58daec3116aae6D93017bAAea7749052E8a04fA7`, `15 bps` per-block opening cap (using `ArbSys(0x64).arbBlockNumber()`). V2 entries remain zero placeholders until canonical V2 deployments exist.
- **Base Sepolia (`84532`):** V4 `PoolManager` `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408`, V4 `PositionManager` `0x4B2C77d209D3405F41a037Ec6c77F7F5b8e2ca80`, WETH `0x4200000000000000000000000000000000000006`, `50 bps` per-block opening cap.
- **Anvil Local (`31337`):** Deterministic test-config slot (`setTestConfig`) that reverts `TestInjectionOnlyOnAnvil` on every live chain.

## Build, Test, and Deploy

```bash
cd packages/contracts

# Install exact pinned Foundry dependencies on a fresh clone
bash scripts/install-deps.sh

# Compile and inspect EIP-170 runtime/initcode margins
forge build --sizes

# Run offline unit, fuzz (1,000 runs), and stateful invariant (128 runs x 64 depth) suites
forge test --no-match-path "test/fork/*" -vv

# Run stateful invariant suite only
forge test --match-path "test/invariant/*" -vv

# Run live Base Mainnet (8453) and Base Sepolia (84532) fork tests
BASE_MAINNET_RPC_URL=https://mainnet.base.org BASE_SEPOLIA_RPC_URL=https://sepolia.base.org \
  forge test --match-path "test/fork/*" -vv

# Deterministic v1.1 singleton deployment via Arachnid CREATE2 (0x4e59b44847b379578588920cA78FbF26c0B4956C)
# Writes deployments/v1.1-<chainId>.json automatically (set WRITE_MANIFEST=false for dry-runs)
PLATFORM_TREASURY=0x... BOOTSTRAPPER=0x... V1_SIBLING_REGISTRY=0x... \
  forge script script/DeployProtocol.s.sol:DeployProtocol \
  --rpc-url $RPC_URL --sender 0x... --account safest-deployer --broadcast --slow

# Launch v1.1 $SAFEST + BurnToClaimMigration atomically on Base Mainnet (requires --gas-estimate-multiplier 103 for EIP-7825)
V11_TOKEN_FACTORY=0x... CREATOR_PAYOUT=0x... V1_SAFEST=0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D \
  WRITE_MANIFEST=true forge script script/LaunchSafestMigration.s.sol:LaunchSafestMigration \
  --rpc-url $BASE_MAINNET_RPC_URL --sender 0x... --account safest-deployer \
  --gas-estimate-multiplier 103 --broadcast --slow

# Export canonical ABI-only JSON files to packages/contracts/abi/ (consumed by apps/api and apps/web)
./scripts/export-abis.sh

# Verify all 17 v1.1 contracts (9 singletons + BurnToClaimMigration + 7 suite contracts) + on-chain assertions
BASESCAN_API_KEY=... bash ../../scripts/verify-v1-1-deployment.sh --chain 8453 --verify-sources
```

## Live Deployments

### Mainnet v1 Open Beta: Base (`8453`, block `75708375`) & Robinhood Chain (`4663`, block `147374779`)

Manifests: [`deployments/8453.json`](./deployments/8453.json) and [`deployments/4663.json`](./deployments/4663.json) (identical Arachnid CREATE2 addresses across both chains, verified on BaseScan v2, Blockscout, and Sourcify; v1.1 Base deployment pending Stage B in `docs/MAINNET_RUNBOOK.md`).

| Contract | Mainnet Address (`8453` == `4663`) | BaseScan (`8453`) | Blockscout (`4663`) |
| --- | --- | --- | --- |
| `TokenFactory` | `0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1` | [basescan.org](https://basescan.org/address/0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1#code) | [blockscout](https://robinhoodchain.blockscout.com/address/0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1#code) |
| `SiblingRegistry` | `0x936EF18c1B983689503d39d009CBD50F2b040c8a` | [basescan.org](https://basescan.org/address/0x936EF18c1B983689503d39d009CBD50F2b040c8a#code) | [blockscout](https://robinhoodchain.blockscout.com/address/0x936EF18c1B983689503d39d009CBD50F2b040c8a#code) |
| `SafeSuperHook` (`0x30CC`) | `0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC` | [basescan.org](https://basescan.org/address/0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC#code) | [blockscout](https://robinhoodchain.blockscout.com/address/0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC#code) |
| `SafeSuperToken ($SAFEST)` | `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` | [basescan.org](https://basescan.org/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code) | [blockscout](https://robinhoodchain.blockscout.com/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code) |

### Base Sepolia (`84532`, block `76494946`, Audited v1 Bytecode)

Manifest: [`deployments/84532.json`](./deployments/84532.json) (all 8 contracts verified on BaseScan and exact-matched on Sourcify; stateless deployer addresses match Base Mainnet `8453` and Robinhood Chain `4663`).

| Contract | Address | BaseScan |
| --- | --- | --- |
| `TokenDeployer` | `0x1d205ca51222E8dF19e862A1B40d5410cEf43e3a` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0x1d205ca51222e8df19e862a1b40d5410cef43e3a#code) |
| `CurveDeployer` | `0xC28c8cA5b413CC9FDFa86E5C7f5857E94E71aA15` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0xc28c8ca5b413cc9fdfa86e5c7f5857e94e71aa15#code) |
| `AdapterDeployer` | `0x3Be0837e7f654c240d3D16b812898cAA99ad4E84` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0x3be0837e7f654c240d3d16b812898caa99ad4e84#code) |
| `TreasuryDeployer` | `0xe35e55283005a49A709623C0b1888CDb17642BB2` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0xe35e55283005a49a709623c0b1888cdb17642bb2#code) |
| `GovernanceDeployer` | `0xB842D7441063799bCA60B84D19bbdAF031E7EeE2` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0xb842d7441063799bca60b84d19bbdaf031e7eee2#code) |
| `TokenFactory` | `0x5a01D9602F6387f870D19af430e1CB9faA013048` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0x5a01d9602f6387f870d19af430e1cb9faa013048#code) |
| `SiblingRegistry` | `0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0xcdf4ea2c5e1de034c07c2a0af60c7411f4c79151#code) |
| `SafeSuperHook` (`0x30CC`) | `0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC` | [sepolia.basescan.org](https://sepolia.basescan.org/address/0x87aa018d5d7ababca7a98334e58a72c7c54b70cc#code) |

## Security Guarantees and Residual Risks

**On-chain enforced guarantees:**
- Zero post-launch minting (`SafeSuperToken` has no external mint entrypoint).
- Sealed LP custody (`UniswapV4Adapter` and `UniswapV2Adapter` omit all section 4.7 withdrawal, transfer, migration, rescue, admin, and pause functions; verified mechanically by `ForbiddenSurfaceAuditTest`).
- Push-with-pull ETH fallback (`20,000`-gas push cap) prevents reverting or gas-griefing payout recipients from DoSing trades or swaps.
- Trading is never paused by the T2 circuit breaker, creators, or governance.

**Residual risks users must still evaluate:**
- Market and price risk (tokens can still lose value due to market selling once lockups unlock).
- Sybil wallet splitting across multiple wallets can accumulate more than `1%` of supply across distinct addresses.
- Creator abandonment (mitigated structurally by the `CTOGovernor` community takeover process and forfeiture of unqualified creator bonuses to T1, not prevented off-chain).
- Upstream dependency risk in external DEX singletons (Uniswap V4 `PoolManager`/`PositionManager`, Uniswap V2 routers/pairs, and L2 sequencer liveness).
