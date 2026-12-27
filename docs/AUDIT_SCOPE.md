# TheSafe.st (SafeSuperToken v1) Security Audit Scope & Pre-Audit Report

> **Compliance & Security Scope:** Launches created through TheSafe.st are **rug-resistant** by verifiable on-chain design, never risk-free. Immutable contracts eliminate admin minting, proxy upgrades, LP withdrawal, and manual treasury drains, while market volatility, liquidity depth, smart contract bugs, and underlying L2 sequencer or RPC risks remain.

## 1. Engagement Overview & Build Environment

- **Protocol:** TheSafe.st `SafeSuperToken v1`
- **Repository:** `degen-studios/thesafe.st/safe.st`
- **Audit-Freeze Release Tag:** `v1.0.0-rc1` (annotated tag on commit `7b2cb80`; zero changes to `packages/contracts/src/` or `packages/contracts/deployments/84532.json` after freeze)
- **Live Open Beta Mainnet Deployments (`8453` == `4663` CREATE2 Parity):** Base Mainnet (`8453`, block `75708375`, `packages/contracts/deployments/8453.json`) and Robinhood Chain (`4663`, block `147374779`, `packages/contracts/deployments/4663.json`): `TokenFactory` `0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1`, `SiblingRegistry` `0x936EF18c1B983689503d39d009CBD50F2b040c8a`, `SafeSuperHook` `0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC`, bound to 2-of-3 Safe `0xB789835b1346554b9704BB82a1AeB013FA67AAE7`
- **Verified Staging Reference Deployment:** Base Sepolia (`84532`), block `76494946` (`packages/contracts/deployments/84532.json`, all 8 contracts `Pass - Verified` on BaseScan and Sourcify)
- **Live Open Beta & Public Verification Surfaces:** [https://thesafe.st](https://thesafe.st), [https://thesafe.st/audit](https://thesafe.st/audit) (Open Security Review Portal & Public Bundle), [https://thesafe.st/verify](https://thesafe.st/verify), [https://thesafe.st/whitepaper](https://thesafe.st/whitepaper), and [https://thesafe.st/genesis](https://thesafe.st/genesis)
- **Audit Status & Responsible Disclosure:** Currently **v1 Open Beta (self-audited, Slither + `forge lint` + deep Foundry fuzz/invariant tested; independent external audit pending)**. No paid external third-party firm has signed off yet; funding an independent external audit is Priority #1 for `PLATFORM_TREASURY` Safe (`0xB789835b1346554b9704BB82a1AeB013FA67AAE7`) inflows. Download the privacy-scrubbed `v1.0.0-rc1` review archive at [https://thesafe.st/audit](https://thesafe.st/audit) or rebuild it locally via `bash scripts/build-audit-bundle.sh --public`. Report security findings privately: open a GitLab issue at [https://gitlab.com/degen-studios/thesafe.st/safe.st/-/issues/new](https://gitlab.com/degen-studios/thesafe.st/safe.st/-/issues/new) and check "This issue is confidential" before submitting, or email flyingmongoose@degen-studio.com. Please do not report vulnerabilities in public issues. GitHub private vulnerability reporting may be added later. Independent audit and bug-bounty grants are prioritized under Article II of [docs/GENESIS_TOKEN_CHARTER.md](GENESIS_TOKEN_CHARTER.md).
- **Scope Directory:** `packages/contracts/src/` (12 contract files / 16 concrete contracts, 7 libraries, 11 interfaces; `7,720` total lines including comments and NatSpec)
- **Deployment Script:** `packages/contracts/script/DeployProtocol.s.sol` (Arachnid CREATE2 `0x4e59b44847b379578588920cA78FbF26c0B4956C`)
- **Compiler & EVM Settings (`packages/contracts/foundry.toml`):**
  - `solc_version = "0.8.26"`
  - `evm_version = "cancun"` (uses EIP-1153 transient storage via `ReentrancyGuardTransient`)
  - `optimizer = true`, `optimizer_runs = 200`, `via_ir = true`, `bytecode_hash = "none"`
- **Target Production Chains:**
  - **Base Mainnet (`8453`)**: Uniswap V4 primary + Uniswap V2 fallback (`50 bps/block` opening cap)
  - **Robinhood Chain (`4663`, Arbitrum Nitro)**: Uniswap V4 only (`15 bps/block` opening cap via `ArbSys(0x64).arbBlockNumber()`)
  - **Base Sepolia (`84532`, staging)**: Uniswap V4 only (`50 bps/block` opening cap)
- **External Dependencies:** OpenZeppelin Contracts (`ERC20`, `Math`, `Create2`, `ECDSA`, `ReentrancyGuardTransient`), Uniswap `v4-core` and `v4-periphery`. **Zero Permit2 runtime approvals** are used anywhere in the protocol; V4 liquidity mints and increases settle via direct ERC-20 transfers to `PositionManager` + `SETTLE(OPEN_DELTA, false)`.

---

## 2. In-Scope Contracts, Libraries & EIP-170 Bytecode Sizes

All 16 concrete contracts compile cleanly with zero warnings under `forge build --sizes` and fit comfortably below the `24,576 B` EIP-170 runtime bytecode cap.

### Production Contracts

| File | Contract | LOC | Runtime Size (B) | EIP-170 Margin (B) | Role |
| --- | --- | ---: | ---: | ---: | --- |
| `src/core/SuiteDeployers.sol` | `TokenDeployer` | 179 | 23,372 | 1,204 | Stateless CREATE2 deployer for `SafeSuperToken` |
| `src/core/SuiteDeployers.sol` | `TreasuryDeployer` | 179 | 21,968 | 2,608 | Stateless CREATE2 deployer for FDC, T1, `BoostVault` |
| `src/core/SuiteDeployers.sol` | `AdapterDeployer` | 179 | 19,559 | 5,017 | Stateless CREATE2 deployer for V4 and V2 adapters |
| `src/core/SafeSuperToken.sol` | `SafeSuperToken` | 529 | 18,056 | 6,520 | Fixed 1B ERC-20, W1 whale wall, opening caps, lot lockups, TWAB, cohorts |
| `src/core/SuiteDeployers.sol` | `CurveDeployer` | 179 | 16,621 | 7,955 | Stateless CREATE2 deployer for `BondingCurve` |
| `src/core/SuiteDeployers.sol` | `GovernanceDeployer` | 179 | 15,652 | 8,924 | Stateless CREATE2 deployer for `CTOGovernor` |
| `src/core/BondingCurve.sol` | `BondingCurve` | 521 | 12,693 | 11,883 | Virtual-reserve curve, 3% impact cap, atomic V4/V2 graduation |
| `src/core/TokenFactory.sol` | `TokenFactory` | 457 | 11,633 | 12,943 | Zero-admin deterministic suite factory with one-time hook bind |
| `src/dex/SafeSuperHook.sol` | `SafeSuperHook` | 571 | 10,288 | 14,288 | Singleton V4 hook (`0x30CC`): 3% cap, TWAP, T2 volume, ETH fee split |
| `src/treasury/FeeDisbursementContract.sol` | `FeeDisbursementContract` | 413 | 10,043 | 14,533 | Keyless POL compounding and 6-month decaying Creator Fee Window |
| `src/dex/UniswapV4Adapter.sol` | `UniswapV4Adapter` | 301 | 8,106 | 16,470 | Permanent sealed full-range V4 NFT custody (zero withdrawal path) |
| `src/treasury/BoostVault.sol` | `BoostVault` | 469 | 7,157 | 17,419 | Separated Holder Birthday Boost (commit-reveal) & Creator Quarterly Bonus |
| `src/treasury/AutonomousTreasury.sol` | `AutonomousTreasury` | 299 | 7,025 | 17,551 | Keyless T1 treasury, T2 1h outflow breaker, permissionless T3 50/50 |
| `src/dex/UniswapV2Adapter.sol` | `UniswapV2Adapter` | 360 | 6,766 | 17,810 | Burned V2 LP (`0x...dEaD`) adapter + V2 fee escrow settlement |
| `src/core/SiblingRegistry.sol` | `SiblingRegistry` | 213 | 4,412 | 20,164 | Append-only launch registry + EIP-712 external sibling attestations |
| `src/governance/CTOGovernor.sol` | `CTOGovernor` | 290 | 3,990 | 20,586 | 48h payout timelock & 14d TWAB community takeover governance |

### Pure / View Libraries

| File | LOC | Responsibility |
| --- | ---: | --- |
| `src/libraries/LotLedgerLib.sol` | 586 | Bounded 32-bucket daily lot FIFO, 13-slot Boost cohort ring buffer, linear unlock ramp |
| `src/libraries/TwapOracleLib.sol` | 349 | 64-slot ring-buffer geometric tick TWAP + rolling 1h/24h sell volume accumulator |
| `src/libraries/TwabLib.sol` | 342 | Time-weighted average balance checkpoints, 14-day min-age gate, passive tenure discount |
| `src/libraries/CurveMathLib.sol` | 292 | Constant-product virtual-reserve quotes, impact check, graduation `sqrtPriceX96` |
| `src/libraries/SafetyConstants.sol` | 264 | Frozen fee splits, lockup/cap/governance constants, shared `LaunchParams` & `DeployParams` |
| `src/libraries/ChainConfigLib.sol` | 234 | Hard-coded `block.chainid` switch for `8453`, `4663`, `84532` (Anvil-only test slot on `31337`) |
| `src/libraries/BlockNumberLib.sol` | 29 | Uses `ArbSys(0x64).arbBlockNumber()` on Robinhood Chain (`4663`), `block.number` elsewhere |

---

## 3. Zero-Admin Architecture & Trust Boundaries

TheSafe.st v1 intentionally eliminates every privileged upgrade, pause, rescue, mint, and LP withdrawal surface (mechanically verified by `test/unit/ForbiddenSurfaceAudit.t.sol`):

- **No Proxies, No Upgraders, No Owners:** None of the 16 contracts inherit `Ownable`, `AccessControl`, `UUPSUpgradeable`, or `Pausable`.
- **One-Time Bootstrap Only:** `TokenFactory.bindHook(address)` can be called once by the deployment `bootstrapper` and immediately bricks permanently (`HookAlreadyBound()`).
- **Zero Admin Power on Live Chains:** `ChainConfigLib.setTestConfig` reverts `TestInjectionOnlyOnAnvil()` on every `block.chainid != 31337`.
- **Strict CTO Scope:** `CTOGovernor.currentOwner` can ONLY (1) queue a new `creatorPayoutAddress` behind a 48-hour timelock and (2) call `BoostVault.postUpdate(bytes32)`. `currentOwner` has zero control over `AutonomousTreasury`, `FeeDisbursementContract`, `UniswapV4Adapter`, `UniswapV2Adapter`, `SafeSuperHook`, `SafeSuperToken`, fees, or supply.
- **T2 Breaker Isolation:** `AutonomousTreasury`'s math-triggered T2 circuit breaker pauses ONLY T1 treasury outflows for 1 hour when 1h sell volume exceeds `3x` the 24h hourly average and `>= 1 ETH`. Spot buys, sells, and P2P transfers can never be paused.
- **External Trust Assumptions:** Correct operation of canonical Uniswap V4 `PoolManager` / `PositionManager`, canonical Uniswap V2 Router/Factory (Base Mainnet only), Arachnid CREATE2 proxy (`0x4e59b448...`), and L2 sequencer/timestamp monotonicity on Base and Robinhood Chain.

---

## 4. Core Protocol Invariants

All 8 invariants are continuously fuzzed across randomized multi-actor adversarial sequences (`128 runs x 64 depth`) in `packages/contracts/test/invariant/ProtocolInvariants.t.sol`:

1. **Bounded Monotonic Supply:** `token.totalSupply() <= 1,000,000,000e18` and monotonically non-increasing (zero mint authority; only direct 30 bps trade burns and T3 buyback-burns).
2. **Monotonic Sealed Liquidity & Immutable Custody:** Sealed V4 LP liquidity and burned V2 LP (`0x...dEaD`) are monotonically non-decreasing; the V4 position NFT stays permanently owned by `UniswapV4Adapter` with zero `decreaseLiquidity`, `burn`, or `transferFrom` calls; `UniswapV2Adapter` never retains LP tokens.
3. **Bounded Per-Wallet Storage, Whale Wall & Cohort Conservation:** Per-wallet lot buckets `<= 32`, non-exempt balance `<= 1.00%` of initial supply (W1 whale wall), `freeBalance <= balance`, `sellableBalance <= balance`, and sum of Boost cohorts `<= balance`.
4. **FDC & BoostVault Asset Conservation:** `address(fdc).balance >= polEthBalance + creatorEthBalance`, `token.balanceOf(fdc) >= polTokenBalance + pendingCreatorTokens`, and `address(boostVault).balance >= holderBoostPool + creatorBonusPool`.
5. **Exact BoostVault Solvency & Pool Isolation:** `holderBoostPool + creatorBonusPool + sum(activeEpochRemainingBudgets) == address(boostVault).balance`, with zero cross-pool bleed between Holder Boost and Creator Quarterly Bonus funds.
6. **Append-Only SiblingRegistry:** `launchCount()` is monotonically non-decreasing and existing `LaunchRecord` entries are immutable.
7. **Pre-Graduation Bonding Curve Solvency:** Before graduation, `ethRaised <= graduationTarget`, `address(curve).balance >= ethRaised`, and virtual invariant `k = virtualEth * virtualToken` is monotonically non-decreasing.
8. **Governance Liveness:** `CTOGovernor.currentOwner()` and `creatorPayoutAddress()` are never zeroed.

---

## 5. Pre-Audit Security Findings & Remediations (Track 3C)

A full line-by-line manual audit plus Slither and `forge lint` static analysis across all 16 contracts and 7 libraries uncovered 5 real security issues. All 5 have been fixed and locked with adversarial regression tests in `packages/contracts/test/unit/SecurityAuditFixes.t.sol`:

| ID | Severity | Affected Contracts | Vulnerability Summary | Remediation & Verification |
| --- | --- | --- | --- | --- |
| **F-01** | **Critical** | `SafeSuperToken.sol` | `isExempt` unconditionally exempted `positionManager` and `v2Router` across all venues while `isBuy` only checked `curve`, `poolManager`, and `v2Pair`. On V4, an attacker could route `poolManager.take(token, positionManager)` followed by `PositionManager.SWEEP(token, attacker)` so the transfer from `positionManager` to `attacker` bypassed `isBuy`, minting unlocked `freeBalance` and evading 3 to 14 day lockups and opening-phase caps. On V2, routing swap output to `positionManager` or `v2Router` bypassed V2 burn and escrow fees. | Scoped `isExempt(account)` strictly by `venue` (only `poolManager`/`positionManager`/`hook` on V4; only `v2Pair` on V2; removed `v2Router` from `isExempt`) and classified all exempt-to-non-exempt transfers as `isBuy` (`fromExempt && !toExempt`). Verified in `test_v4PositionManagerSweepCannotBypassLockupOrOpeningCap` and `test_v2CrossVenueExemptDoesNotBypassFeesOrLockup`. |
| **F-02** | **High** | `AutonomousTreasury.sol`, `FeeDisbursementContract.sol` | Unsolicited ETH donations (`receive()` / `depositPolEth()`) or natural LP fee accumulation exceeding ~2.9% of active V4 pool depth caused single-shot T3 buybacks, FDC `addSealedLiquidity`, or FDC `collect` token-to-ETH swaps to exceed `SafeSuperHook`'s 300 bps price-impact cap, permanently bricking T3 and FDC actions. | Added `_maxV4EthSwap()` / `_maxV4SwapAmounts()` computing `1.20%` of effective active V4 depth (`<= ~2.41%` spot impact). T3 and `addSealedLiquidity` cap each V4 pass to `2 * maxEthSwap`; `FDC.collect` queues excess creator token fees in `pendingCreatorTokens` and drains cleanly across repeated calls. Verified in `test_t3AndFdcSurviveLargeEthGriefingDonations` and `test_fdcCollectQueuesAndDrainsLargeCreatorTokenFeesAcrossCalls`. |
| **F-03** | **High** | `TokenFactory.sol`, `SafeSuperToken.sol` | On Uniswap V2 launches, an attacker could call `v2Factory.createPair(token, weth)` before graduation, wait for the first unlock, seed skewed reserves into the pair, and permanently revert `BondingCurve._graduateV2`'s 99%-bounded `addLiquidityETH`. | `TokenFactory._stageDeployParams` now pre-creates (or resolves) `v2Pair` at launch on V2 suites and passes it in `DeployParams`; `SafeSuperToken._enforceDirectTransferGuard` blocks all pre-graduation transfers into `v2Pair` (except from `curve`), and `_applyV2EscrowIfNeeded` explicitly checks `graduated`. Verified in `test_v2PreGraduationPairSquattingBlocked`. |
| **F-04** | **Medium** | `CTOGovernor.sol`, `BoostVault.sol` | (a) Passed `CTOGovernor` proposals had no execution expiry and remained executable after a subsequent takeover, allowing stale-proposal replay to hijack `currentOwner`. (b) Calling `BoostVault.forfeitUnqualifiedQuarter(oldQ)` retroactively on an older missed quarter after the creator had already re-qualified in newer quarters set `veteranPaused = true`, griefing the active 18 bps Veteran boost. | (a) Added `CTO_EXECUTION_WINDOW = 7 days`, `lastTakeoverTimestamp`, `ProposalExpired`, and `ProposalSuperseded` (`snapshotTs <= lastTakeoverTimestamp`). (b) Added `hasQualifiedQuarter` and `highestQualifiedQuarter` so `forfeitUnqualifiedQuarter` pauses Veteran status only when `quarterIndex >= highestQualifiedQuarter`. Verified in `test_ctoGovernorRejectsExpiredAndSupersededProposals` and `test_boostVaultRetroactiveForfeitDoesNotPauseVeteranAfterRequalification`. |
| **F-05** | **Low** | `BondingCurve.sol`, `SafeSuperHook.sol`, `UniswapV2Adapter.sol` | (a) `_pushOrCredit` used Solidity `.call{gas: 20_000}("")`, which copies unbounded returndata and could suffer return-bomb gas exhaustion from a malicious payout recipient. (b) `UniswapV2Adapter.addLiquidity` used tight 95% router min-ratio bounds and left residual token allowance on `v2Router`. (c) Redundant `initTick;` statement in `BondingCurve._graduateV4`. | (a) Replaced `_pushOrCredit` with inline assembly `call(20000, recipient, amount, 0, 0, 0, 0)` (zero returndata copy). (b) Relaxed router min ratios to `1` while retaining strict `minLiquidity` and `burnedAfter` checks, and cleared `approve(v2Router, 0)`. (c) Removed dead statement. Verified in `test_returnBombPayoutRecipientDoesNotDosCurveOrV4OrV2`. |

---

## 6. Static Analysis Triage (Slither & `forge lint`)

Command run post-fix:

```bash
cd packages/contracts
forge lint src/
uvx --from slither-analyzer slither . --exclude-dependencies --filter-paths "lib/|test/|script/" --checklist
```

- **Deep Foundry Fuzz & Invariant Verification (`forge 1.10.1`):** `FOUNDRY_FUZZ_RUNS=5000 FOUNDRY_INVARIANT_RUNS=512 FOUNDRY_INVARIANT_DEPTH=100 forge test --no-match-path "test/fork/*"` passed 49/49 tests with 0 failures and 0 invariant breaks across `~44,000+` stateful actions.
- **`forge lint src/` (`forge 1.10.1`):** 0 errors; 85 informational/security warnings across 11 rules (timestamps, bounded loops, `nonReentrant`-guarded balance deltas, V4 `Actions` enum casts, and sign-guarded signed-to-unsigned widens), all manually triaged benign.
- **Slither Post-Fix Summary:** `return-bomb` (`0`), `redundant-statements` (`0`), 139 raw detector items across `src/`, 0 confirmed exploitable vulnerabilities. Every detector class was manually reviewed and confirmed benign or intentional:

| Detector | Count | Triage Verdict & Justification |
| --- | ---: | --- |
| `arbitrary-send-eth` | 5 | **False positive:** All targets are `immutable` canonical protocol or DEX addresses set once in zero-arg constructors (`treasury`, `feeDisbursement`, `poolManager`, `positionManager`). |
| `reentrancy-eth` | 3 | **Mitigated:** All entrypoints are guarded by `ReentrancyGuardTransient` (`nonReentrant`) or `onlyPoolManager` (`SafeSuperHook`) with CEI ordering and gas-capped pull fallback (`pendingPayouts`). |
| `reentrancy-balance` / `reentrancy-benign` / `reentrancy-events` | 18 | **Mitigated:** All protected by `nonReentrant` / `onlyPoolManager`; balance delta measurements (`ethBefore`/`ethAfter`) intentionally measure exact ETH/token spent across canonical DEX calls. |
| `divide-before-multiply` | 3 | **Intentional:** Epoch window alignment (`(now_ - firstOpen) / BOOST_COHORT_DURATION * BOOST_COHORT_DURATION` in `SafeSuperToken._openBoostWindow`) and exact integer wei conservation in `SafeSuperHook._distributeEthFees`. |
| `calls-loop` | 4 | **Bounded:** Loops over at most 13 cohort slots (`MAX_BOOST_COHORTS`), 16 vesting quarters (`claimVestedCreatorBonus`), or 32 daily buckets (`LotLedgerLib`). |
| `timestamp` | 28 | **Intentional:** Lockup windows, 48h timelocks, 7-day votes, 30-minute TWAPs, and 90-day quarters are inherently time-based and insensitive to minor sequencer timestamp drift. |
| `incorrect-equality` / `uninitialized-local` / `unused-return` | 25 | **Benign:** Zero-checks, default zero-initialized Solidity accumulators, and intentionally ignored secondary return values (e.g., `IPoolManager.initialize` tick, `modifyLiquidities` delta). |

---

## 7. Residual Risks & Disclosures

Auditors and integrators should note the following explicitly accepted protocol design trade-offs:

1. **Market & Liquidity Risk:** Immutable contracts cannot intervene during extreme market volatility, low liquidity, or token price collapse.
2. **Pre-Graduation Concentration & Sybil:** The W1 `1.00%` wallet cap and opening-phase caps enforce per-address limits on-chain; they cannot prevent a single entity from coordinating multiple distinct EOAs off-chain.
3. **Creator Abandonment & CTO Latency:** A creator who stops maintaining a project cannot rug LP or mint supply, and holders can transition `currentOwner` via `CTOGovernor`, but takeover requires a 14-day holding age plus 7-day vote window.
4. **L2 Sequencer & Precompile Assumptions:** Robinhood Chain (`4663`) relies on Arbitrum Nitro's `ArbSys(0x64).arbBlockNumber()` precompile; Base relies on `block.number` and Base's canonical Uniswap V4/V2 deployments.
5. **Base Sepolia Staging Deployment Bytecode Parity:** Base Sepolia (`84532`, block `76494946`, recorded in `packages/contracts/deployments/84532.json`) runs the exact `v1.0.0-rc1` bytecode verified on BaseScan and Sourcify, matching the 5 stateless deployer CREATE2 addresses projected for Base Mainnet (`8453`) and Robinhood Chain (`4663`).

---

## 8. Auditor Reproduction Commands

```bash
# 1. Mechanical repo hygiene ratchet (750-line cap, headers, punctuation, compliance)
bash scripts/check-hygiene.sh

# 2. Build contracts and inspect EIP-170 runtime bytecode sizes
cd packages/contracts
sh scripts/install-deps.sh
forge build --sizes

# 3. Full local unit, fuzz, audit regression, and stateful invariant suites (49 tests, 8 invariants)
forge test --no-match-path "test/fork/*" -vv

# 3b. Verify gas snapshot baseline (packages/contracts/.gas-snapshot)
forge snapshot --check --no-match-path "test/fork/*"

# 4. Live 3-chain fork verification (6 tests across Base Mainnet 8453, Robinhood Chain 4663, Base Sepolia 84532)
BASE_MAINNET_RPC_URL="https://mainnet.base.org" \
BASE_SEPOLIA_RPC_URL="https://sepolia.base.org" \
ROBINHOOD_RPC_URL="https://rpc.mainnet.chain.robinhood.com" \
forge test --match-path "test/fork/*" -vv

# 5. Static analysis
forge lint src/
uvx --from slither-analyzer slither . --exclude-dependencies --filter-paths "lib/|test/|script/" --checklist
```
