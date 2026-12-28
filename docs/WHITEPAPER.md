# TheSafe.st: SafeSuperToken Whitepaper

**TheSafest Product Whitepaper**
**Status:** Consolidated v1 / v1.1 protocol specification and architecture reference. Reviewed and revised 2026-11-20; revised 2026-12-03 (multi-chain targets, lock default, sealed-liquidity add path, separate per-chain supply, sibling registry, EVM V4-plus-V2 with no V3, Solana LP plan); revised 2026-12-25 (genesis platform community token for growth and governance; see §7.6, §11); revised 2026-12-27 (v1.1 curve share, curve-sold opening phase, velocity lockup, single-chain launch scope, and W4 Sybil update; see §2.2, §2.3, §2.5, §2.6, §8.4, §11); revised 2026-12-28 (live v1 `$SAFEST` record, v1.1 permissionless 1:1 `BurnToClaimMigration`, multi-version `SiblingRegistry` verification, unlock tracker, opt-in link-free XMTP unlock alerts, and admin-free logo/`tokenlist.json` pipeline; see §7.6, §8.6, §8.7, §10, §11).
**Sources merged:** product-spec.md · lp-adapter-spec.md · treasury-disbursement-spec.md (plus brief §5 multi-DEX / dashboard context). The 2026-11-20 revision applies the 18 approved review recommendations plus the approved audit fixes (see §11). The 2026-12-03 revision is listed in the change log.
**Audience:** Contract architects, auditors, and product reviewers implementing the SafeSuperToken / factory design
**Authority:** This whitepaper is the authority. brief.md is a historical brief.

## 1. Cover / Intro: Safety-First Principle

TheSafe.st aims to be the safest token launch platform available. Target launch chains are **Base**, **Robinhood Chain**, and **Solana**. Every SafeSuperToken ships with the same protocol-level safety invariants, implemented as an ERC-20 on EVM chains and as a Token-2022 (or equivalent) mint on Solana, that align Platform, Community, and Creator toward **dwell time over launch volume**. A chain hosts launches only after it meets the eligibility checklist (§8.0).

### 1.1 Non-negotiable principle

**Always choose the safest option** for the deployer, the community, and holders. Never weaken safety for convenience, gas savings, or UX shortcuts.

**Never claim tokens are risk-free.** Rug-resistant LP, immutable adapters, whale walls, lockups, and keyless treasuries reduce *specific* failure modes. They do **not** eliminate market risk, smart-contract bug risk, pool / AMM risk, oracle manipulation, or bridge / cross-chain risk.

### 1.2 Guiding goal: technical loss of funds as close to impossible as we can make it *(added 2026-11-20)*

* Technical loss of funds (bugs, keys, stuck or unclaimable funds, reentrancy, manipulation of protocol math, unbounded loops, bridge or adapter custody failure) must be made **as close to impossible as possible**. Every design choice is judged against this first.
* The intended remaining way to lose money is **the market**: a token's price can fall, including to zero, and buyers can lose what they paid. This is disclosed, never hidden (§9.2).
* No contract holds a human key that can move holder funds or principal: **no multisig anywhere**, no upgrade proxy, no admin withdrawal.

### 1.3 Hard rule: buys are never closed *(added 2026-11-20)*

**Buys are NEVER closed, paused, or blocked** by any protocol mechanism. No circuit breaker, pause, lockup, Boost rule, governance action, or owner power may stop a user from buying. Launch-phase protections may only **cap the size** of a buy (§2.5); they never close buying. Circuit breakers and any pause surface apply only to treasury outflows (§3.3 T2, §4.6).

### 1.4 Vision: a $1 launch without a low-liquidity worry *(added 2026-11-20)*

A token should be launchable for **$1 or less** and still be protected against the usual thin-liquidity failures (sniping, cornering, fee swaps crushing the price, false circuit-breaker triggers, math rounding to zero). The design reaches this with a bonding curve before the DEX (§2.6), opening-phase caps and a price-impact cap (§2.5), fees taken in the native gas asset (§3.1), and protocol-owned liquidity that only grows (§3.4). A $1 launch is still **not** risk-free: its market value can go to zero (§9.2).

### 1.5 Product goal (multi-chain: Base, Robinhood Chain, Solana) *(Revised 2026-12-03)*

* Multi-chain launch platform targeting **Base**, **Robinhood Chain**, and **Solana**. **Base** is the first launch chain. Robinhood Chain and Solana follow once each meets the §8.0 eligibility checklist. Solana is expected to take more work; it is a target because of the chain's popularity, not because SVM parity is already proven.
* **Revised 2026-12-03:** for v1 and the first architecture pass, each admitted chain has a **separate supply**: its own mint, liquidity, treasury, and FDC (or Solana program equivalents), with **no bridging**. The 1% whale wall is **per chain** (§2.2, §8.4).
* **Revised 2026-12-27 (v1.1):** new v1.1 launches are **single-chain only** (1,000,000,000 supply on one chosen chain) until an audited bridge exists, preventing split-liquidity multi-chain launches without canonical supply unification (documented fallback if dual-chain launches are ever enabled without a bridge: 500,000,000 per chain). Existing v1 tokens remain untouched on the v1 factory.
* Tokens launchable for **$1 or less**
* Rug-resistant liquidity; earnings via tx fees; protocol-owned liquidity grows from the 0.30% liquidity fee
* Optimize for **dwell time over launch volume**
* Birthday Boost is the hook that brings holders back to **add capital**, not merely hold; the loop compounds only when new money enters

### 1.6 Document flags

Sections marked **Brainstorm**, **OPEN**, or **subject to change** are early-stage. They are **not** locked into contract immutables until promoted into final SafeSuperToken / factory design. Exact formulas, voting thresholds, vesting durations, engagement metrics, and any number marked **OPEN** remain to be decided. Items changed in the 2026-11-20 review are marked **Revised 2026-11-20**. Items changed in the 2026-12-03 revision are marked **Revised 2026-12-03**. Items changed in the 2026-12-27 v1.1 upgrade are marked **Revised 2026-12-27 (v1.1)**.

## 2. Safety Mechanisms

*Early-stage brainstorm, subject to change. Complements locked fee rates (§3).*

### 2.1 Sell cooldown (anti-snipe)

| ID | Decision | Why |
| :---- | :---- | :---- |
| 1 | **Revised 2026-11-20:** the separate one-week sell block per buy is **dropped**. Each lot has **one lock clock**: the launcher-selected lockup (L1), followed by continuously decaying sell friction. **Revised 2026-12-03:** the launcher range remains **3 to 14 days** with a **3-day floor**; the **recommended default is 7 days**. **Revised 2026-12-27 (v1.1):** **velocity-scaled lockup** lengthens each buy lot's effective lockup linearly from the launcher's base `lockupPeriod` toward the **14-day maximum** as rolling 15-minute buy volume approaches 25,000,000 tokens (2.5% of supply). Calm buying stays near the base lockup; rapid buying stays locked longer. Buys are never blocked and matured lots never relock. | One clock per lot removes the ambiguity of two overlapping timers. Safety still attaches to the **lot**, not just the wallet. Velocity scaling keeps rapid multi-wallet accumulation locked longer without blocking buys or breaking the 3-to-14-day bounds. |
| 2 | **Proportional reset:** selling a fraction resets only that fraction of cooldown progress, not a full binary reset. | Partial trims cost something; full dumps cost everything; binary reset trains holders never to trim. |
| 3 | **Continuous decay:** no discrete unlock cliff and no closing sale window. **Revised 2026-11-20:** after the lock ends, sell friction decays continuously (form and curve OPEN). | Hard cliffs are sniper-timeable; closing windows can trap holders. |
| 4 | Shortened-cooldown eligibility uses **TWAB** (time-weighted average balance), not spot balance. | Stops last-minute buy-ins from looking like long-held positions. |
| 5 to 7 | Birthday Boost on a **separate vesting track**; no compounding of cooldown benefit + Boost. **Revised 2026-11-20 (reconciled with B3):** "unvested" Boost means Boost on a lot **before its claim window opens**. Selling before the window never claws back previously claimed Boost and never touches other lots; the sold portion simply stops earning Boost (Boost is computed on the lot's remaining balance at claim). Selling **during** the lot's open claim window forfeits that lot's Boost (B3). | Exit friction is not the longevity reward; mixing creates farm loopholes; punitive clawback drives users away. |

### 2.2 Whale wall

*Layered defense; no single mechanism carries the full load.*

| ID | Decision | Status |
| :---- | :---- | :---- |
| **W1** | **Revised 2026-11-20:** hard cap of **1% of total supply**, checked **on transfer-in only**; a transfer that would put a non-exempt recipient above the cap **reverts**. **Exemptions are an immutable list set in the constructor:** pool(s), V4 PoolManager, bonding curve, adapters, Fee Disbursement Contract, T1 treasury, burn address. **No passive push-over:** a holder whose share rises above 1% because total supply shrank (burns) is not penalized and can still sell; they just cannot receive more. **Revised 2026-12-03:** "total supply" means **that chain's total supply**. The whale wall is **per chain**. There is no v1 bridging, so supplies do not add up across chains. A later move to unified supply would reopen this decision (§10). | Exempt list fixed at deploy; never mutable. Per-chain cap. |
| **W2** | **Mint-and-dilute backstop.** **Revised 2026-11-20:** fires only for inbound paths that must not revert (for example, a bridge receipt, where a revert could strand funds in the bridge) and that would put a wallet above 1%. Excess is minted and distributed to long-term holders (time-weighted) through a **reward-per-share accumulator** that holders claim themselves (no loop over holders). **Per-event and per-period mint caps** apply (values OPEN). **Paused during the bonding-curve phase** (§2.6). **Revised 2026-12-03:** v1 has **no bridging**, so W2 does not fire on bridge receipts in the first architecture pass. The rule is kept for any later must-not-revert inbound path, including a future LotBridge receipt (§8.4). | Makes cornering pointless, not merely impossible. |
| **W3** | Dilution trigger cooldown: same wallet cannot trigger again for **24 hours**. | Caps drip-feed inflation attacks. |
| **W4** | **Sybil awareness (Revised 2026-12-27, v1.1):** 1% per-wallet does not stop N coordinated wallets from each buying up to the cap. v1.1 adds three on-chain friction layers against Sybil bundling: (1) opening-phase caps (0.5% wallet, 0.25% tx, one buy per wallet per block, per-block aggregate cap) persist until **25% of curve sale supply (125,000,000 tokens)** is sold rather than expiring on a fixed clock, so bundles cannot wait out a quiet timer; (2) **velocity lockup** stretches lockups toward 14 days when aggregate buying accelerates across wallets; and (3) reducing the curve share to **50% (500,000,000 tokens)** with 25% sealed LP and 25% atomic graduation burn leaves less supply on the curve and raises cornering cost. Token pages also surface on-chain bundling warnings when multiple wallets buy near the cap within minutes. | **Active residual risk.** v1.1 mitigations and UI bundling warnings slow and expose Sybil accumulation, but cannot eliminate multi-wallet coordination on permissionless chains (§9.2). |
| **W5** | Burns dynamically offset mint-and-dilute inflation (F2, §3.2). Fixed ~50% fee burn superseded. | Surgical inflation counterweight. |
| **W6** | Hard revert + mint-and-dilute + burns run **together**. | Brand aim: even a $1 launch should be hard to corner. This is a design aim, not a promise of earnings or price. |

**Per-chain rationale (Revised 2026-12-03):** a cross-chain whale wall would need cross-chain messaging or an oracle, which is a new trust surface of the kind already rejected for v1 bridging (§8.4). If that messaging lagged or went down, a buy would have to revert or wait, which conflicts with the never-close-buys rule (§1.3). A cross-chain wall is also evadable through wallet splitting, and it cannot link SVM wallets to EVM wallets. A per-chain wall is enforced locally in the token contract on every transfer-in, with no external dependency. Because supplies and liquidity are independent, a dump on one chain only affects that chain's pool. Someone holding 1% on each of three chains holds 1% of each market, not 3% of one shared market. Identity and copycat risk are handled by the sibling registry (§8.7), not by a cross-chain wall.

### 2.3 Lockup and sell friction

| ID | Decision | Notes |
| :---- | :---- | :---- |
| **L1** | **Revised 2026-11-20:** launcher-selectable lockup of **3 to 14 days** (3-day floor), hardcoded at launch. This is the only lock clock per lot. **Revised 2026-12-03:** the **recommended default is 7 days**. **Revised 2026-12-27 (v1.1):** serves as the **base lockup** for **velocity lockup**, which scales each lot's effective lockup within `[lockupPeriod, 14 days]` based on linearly decaying rolling 15-minute buy volume (saturating at 25,000,000 tokens, or 2.5% of supply). | No near-zero lock that undercuts "safest"; rapid bursts automatically unlock later up to 14 days. |
| **L2** | **Per-lot** lockup: each buy is its own lot with an independent timer and effective lockup duration, stored in bounded buckets (§2.4). Same-day coalescing preserves the longer lockup duration so a calm follow-up buy cannot shorten an earlier burst lockup. | Staggered unlocks; no shared cliff; burst lots stay locked. |
| **L3** | **Revised 2026-11-20:** after a lot's lock ends, the lot stays **sellable permanently**. There is **no closing sale window and no relock** after a missed window. Sell friction may decay continuously (L4). | A holder who is offline during a crash is never trapped. |
| **L4** | Proportional / continuous decay applies **per lot**. | Consistent with the cooldown model. |
| **L5** | **Revised 2026-11-20:** transfers **and bridging** carry the original transaction timestamp. **Revised 2026-12-03:** v1 has **no bridging**; the bridging half of this rule applies only if a later LotBridge is added (§8.4). | Prevents lockup laundering without surprising resets. |
| **L6** | **Revised 2026-11-20:** "trusted transfer" (same-identity) is **dropped** until an identity system exists. All transfers carry the timestamp (L5); none reset it. | No dependency on an identity layer we do not have. |
| **L7** | Dilution-lot timestamp inheritance. | **OPEN.** Constraint: must never extend an existing lot's lock and must not fail because of the lot cap. |
| **L8** | Every mechanism defaults to the **safest** option; layers stay coherent. | No gap between lockup, cooldown, and whale wall. |

**Omnichain (Revised 2026-11-20, Revised 2026-12-03):** v1 and the first architecture pass use **separate supply per chain**, with **no bridging**. Each chain has its own mint, liquidity, treasury, and FDC (or Solana program equivalents). If a later LotBridge is added, it **must carry the original lot timestamps** (L5) and must not reset the lock. A bridge that cannot carry lot metadata is not eligible (§8.4).

### 2.4 Lot records: bounded storage *(added 2026-11-20)*

* Lots are stored in **daily buckets** (bucket granularity OPEN) with a **per-wallet lot cap** (value OPEN) and a **minimum lot size** (value OPEN).
* Buckets whose lock and friction have fully decayed coalesce automatically, freeing cap.
* **Sells consume lots oldest-first** and process a **bounded number of buckets per transaction** (bound OPEN), so no sell can exceed block gas. Where other sellable balance exists, the sell skips lots inside an open Boost claim window, and the UI warns before any sell that would forfeit Boost.
* **Buys never revert because of the lot cap:** a buy at the cap merges into the buyer's most recent bucket (taking the newer timestamp for that bucket; buyer-initiated and disclosed).
* A **third-party transfer** that would need a new bucket on a recipient at the cap **reverts**. The sender keeps their tokens; the recipient's existing locks are never extended by someone else.
* Boost needs per-lot 1-year anniversaries. Long-horizon Boost tracking must also use bounded storage (for example, coarser cohorts after full unlock); exact granularity OPEN.

**Why:** prevents the dust-lot attack, where flooding a wallet with tiny lots makes every sell too expensive to execute and freezes the holder's funds.

### 2.5 Opening-phase protections and price-impact cap *(added 2026-11-20)*

| Rule | Decision | Value |
| :---- | :---- | :---- |
| Opening phase | **Revised 2026-12-27 (v1.1):** lasts until **25% of curve sale supply (125,000,000 tokens)** is sold, using a one-way on-chain latch (`openingCompleted`) that never re-enters (replaces v1's fixed 15-minute timer). | 25% of curve sold (125M tokens) |
| Per-wallet cap | **0.5% of that chain's total supply** during the opening phase (then W1's 1% per chain). **Revised 2026-12-03:** both caps are per chain. | Decided (50 bps opening, 100 bps permanent) |
| Per-tx and per-block caps | Small caps on buy size per tx and per block during the opening phase. **Revised 2026-12-27 (v1.1):** 0.25% per tx (25 bps); aggregate per-block cap of **50 bps** on Base and **15 bps** on Robinhood Chain. | 25 bps/tx; 50 bps Base, 15 bps Robinhood |
| One buy per wallet per block | During the opening phase. | Decided |
| Price-impact cap | Per-trade cap of **3% (300 bps)**, computed from the curve's or pool's **own reserves** (no external oracle). Trades above the cap revert. | 300 bps (3%) |
| Minimum trade size | Dust trades below **0.0001 ETH** revert, to stop fee-rounding bypass. Size floor only, not a closure. | 0.0001 ETH |
| Slippage | Every trade path requires a **minimum-output** argument; zero slippage protection is rejected. | Decided |

**Buying always stays open.** These are size caps; a large buyer splits into smaller trades. Tradeoffs: slower price discovery; a single large buy is rejected and must be split.

**Per-chain timing (Revised 2026-12-03):** per-tx caps, per-block caps, and "one buy per wallet per block" must have a **documented review of block time and transaction ordering** on each chain before that chain is enabled (§8.0). The review records how "a block" is measured (it must be the chain's own block number, not an L1 estimate) and how the sequencer orders transactions. On **Robinhood Chain**, official docs state that block.number returns an estimate of the Ethereum L1 block number, so per-block caps must use the L2 block number from the ArbSys precompile (arbBlockNumber). Official docs also state a first-come, first-served sequencing model: priority fees do not reorder transactions. That review is required; it is not itself a substitute for setting the cap values (still OPEN).

### 2.6 Bonding curve before the DEX *(added 2026-11-20)*

* At launch, the token trades against a **bonding curve with virtual reserves**, so a $1 launch prices as if depth existed and there is no LP anyone can pull.
* The curve is **minimal, immutable, no admin, no proxy, audited**. It accepts buys and sells only through its own functions.
* Fees on the curve are taken **in ETH** (§3.1). The 0.30% liquidity fee stays in the curve's real reserves (§3.4).
* **W2 mint is paused** during the curve phase.
* **Graduation:** at a set market-cap threshold, the curve moves to the DEX **atomically in a single transaction**, using the curve's own price, with V2 LP burned or a V4 position sealed in the adapter (§4). **Revised 2026-12-03:** there is **no V3** path (§8.1). On Solana, graduation is from our own immutable curve into the Solana LP adapter (§4.9, §8.0).
* **Revised 2026-12-27 (v1.1 curve economics):** v1.1 reduces the bonding-curve sale share from v1's 5/6 (83.33%) to **1/2 (50% = 500,000,000 tokens)** so the curve holds less supply before graduation. At graduation, **25% (250,000,000 tokens)** is paired with all accumulated real ETH into permanently sealed DEX liquidity and **25% (250,000,000 tokens)** is atomically burned in the same transaction. Setting `R = V` (virtual token pad `250M`, initial virtual tokens `1B`) preserves exact zero price discontinuity on both V4 and V2 (`exitPrice = (2 * V) / (S / 2) = R / (S / 4) = 4 * V / S`). v1.1 presets: **Micro** (`6 ETH` virtual / `6 ETH` target), **Standard** (`12 ETH` virtual / `12 ETH` target), and **Deep** (`24 ETH` virtual / `24 ETH` target). v1.1 deploys from a new factory; all existing v1 tokens remain untouched.
* **Tradeoffs:** the curve holds all ETH until graduation, so it is a concentrated target; graduation is a risky moment (sniping, migration bugs). Mitigations: atomic migration, no external price input, audit scope covers curve plus migration. The Solana curve holds SOL (or the designated quote) until graduation, with the same concentrated-target tradeoff.
* **OPEN:** Solana curve parameters and Solana W2 design (§10).

## 3. Tokenomics: Locked Fee Rates, Non-Fixed Supply

*Revised 2026-11-20 ("immutable economics" replaced with accurate wording):* **fee rates and safety limits are locked at launch.** There is no setFees; the Creator cannot change tax % later. **Supply is not fixed:** it can grow **only** through the W2 mint, within per-event and per-period caps, and shrinks through burns (F2).

### 3.1 Fee schedule (F1 / F2)

| Fee Type | Buy Rate | Sell Rate | Notes |
| :---- | :---- | :---- | :---- |
| **Platform** | **0.20%** | **0.20%** | Fixed. Sustains the platform; a slice funds the per-token T1 treasury with a floor (§3.3). Redirected to the creator only inside Birthday Boost 48h windows (B7). |
| **Liquidity** | **0.30%** | **0.30%** | Fixed. **Revised 2026-11-20:** becomes permanent protocol-owned liquidity (§3.4). |
| **Creator** | **0 to 2%** | **0 to 2%** | Hard cap **2%** (was 0 to 5%). Suggested default: **1%**. Paid in **ETH**; the creator never accumulates tokens from fees. |
| **Burn** | Dynamic | Dynamic | **F2.** Base **0.3%** of each trade; dynamic sell floor starting at **0.2%**. **Revised 2026-11-20:** a burn **maximum** applies (value OPEN). |

**Fee collection rail (Revised 2026-11-20):**

* **No token swaps inside transfers.** autoSwapEnabled is fixed false at launch.
* Where possible, fees are taken **in the native gas asset**: on EVM chains, in ETH, on the bonding curve and on V4 via a hook that takes the fee from the ETH side of the swap. This path requires Uniswap V4 or an equivalent hook. **Base** and **Robinhood Chain** both have Uniswap V4 live (Robinhood Chain: Uniswap Labs, 2026-07-02, and the official Uniswap v4 deployment list, chain ID 4663). **Revised 2026-12-03:** Uniswap V4 is the primary EVM venue; Uniswap V2 with burned LP is the simple fallback; there is **no V3** path (§8.1).
* **Revised 2026-12-03 (Solana fee path):** collect fees in **WSOL** and unwrap to SOL. Token-side fees, when they accrue, are handled later by a swap to SOL (or the designated quote) with a **required slippage limit**. There are no swaps inside transfers. Exact hook-equivalent design on a third-party venue remains subject to the venue rules in §8.0.
* Where a fee must be taken in tokens (V2 fee-on-transfer paths), it accrues in an **escrow**. The creator share is claimed through a separate transaction that swaps to ETH with a **required slippage limit** and pays ETH, so the creator never holds fee tokens.
* **Why:** removes sandwich / front-running surface on fee swaps, removes reentrancy from transfers, and stops a failed fee swap from failing a user's sell.
* **OPEN:** exact token-denominated fee handling on V2; V4 hook design; Solana token-side fee-swap details.

**Rug-resistant payouts:** the Creator is paid in ETH/USDC. They never accumulate tokens from fees, so they cannot dump fee inventory on the community, nor accrue more than the maximum hold via fee accrual.

**Math (added 2026-11-20):** fee and accounting math uses basis points with **1e18 precision**, rounding in the **protocol's favor**; dust is tracked, not lost.

### 3.2 Dynamic burn (F2)

* **Base + scale-up:** base burn **0.3%** of each trade. When a mint-and-dilute event has fired within a recent rolling window, burn **scales up proportionally** to recent dilution volume. Calm periods stay at base.
* **Dynamic floor:** fixed 0.2% sell floor replaced by a **rolling-average** mechanism. Heavy recent dilution raises the floor; quiet dilution holds it at **0.2%**.
* **Maximum (Revised 2026-11-20):** burn is capped at a maximum rate. **Value OPEN.**
* **Why not fixed ~50% of each fee:** would starve liquidity growth and platform revenue in calm periods.
* **OPEN (engineering):** exact scaling formula (linear vs exponential vs capped), rolling window length, burn maximum.

### 3.3 Per-token autonomous treasury (T1 to T5)

*Distinct from the creator payout address and from the Fee Disbursement Contract (§6). Three separate roles: T1 treasury (Platform-fee slice), Fee Disbursement Contract (LP fees and liquidity fee), creator payout address (creator ETH).*

| ID | Decision |
| :---- | :---- |
| **T1** | Each launched token gets its **own treasury**, funded by a slice of the **Platform fee (0.20%)**. No multisig, no timelock, no human key; the **contract controls it entirely**. **Revised 2026-11-20:** the T1 slice has a **floor** and never goes to 0, including during Boost windows and Veteran status (floor value OPEN). |
| **T2** | **Circuit breaker:** if sell volume in a rolling window exceeds **~3× recent average**, or a single tx would move price beyond a set impact threshold, **treasury outflows** pause automatically for **~1 hour** then resume. Math-triggered; no human intervention. **Revised 2026-11-20:** requires a **minimum absolute volume floor** before it can trigger (value OPEN); uses **time-weighted** inputs; pauses **only treasury outflows**, and **never** buys, sells, or transfers. |
| **T3** | Use of funds: **buybacks**, **liquidity injections**, or other **pre-coded** actions only. Exact set **TBD** but **defined at deploy**; no open-ended spend. **Revised 2026-11-20:** buybacks only **after graduation** to the DEX, in **small time-weighted chunks** under the price-impact cap. |
| **T4** | Rigidity trade-off **accepted**: no escape hatch beyond the circuit breaker. **Flagged as a risk.** |
| **T5** | Creator has **zero authority** over this treasury. Creator fees (0 to 2%, F1) route separately to the creator payout address and **do not touch** this treasury. **Revised 2026-11-20:** the CTO owner also has zero authority over it. |

**Single forfeit destination (added 2026-11-20):** every forfeited or unclaimed value (B3 Boost forfeits, expired commit-reveal claims, unclaimed holder Boost after its window, B9 / B13 creator forfeits) goes to **the T1 treasury**. Nothing is left stranded in any contract.

### 3.4 Protocol-owned liquidity *(added 2026-11-20)*

* The **0.30% liquidity fee** builds **permanent, non-withdrawable depth**: curve real reserves during the curve phase (carried into the DEX at graduation), then sealed liquidity after graduation.
* After graduation, the liquidity fee accrues to the **Fee Disbursement Contract** (§6), which adds it to sealed liquidity (V2: add and burn LP; V4: add to the adapter's sealed position; Solana: add through the Solana LP adapter, §4.9). The creator share never applies to the liquidity fee.
* Adds are **gas-aware** (only when accrued value exceeds a gas multiple, OPEN) and only when the pool's spot price is within a band of its time-weighted price (band OPEN), so a manipulated price cannot be used to make the add lose value.
* **OPEN:** converting ETH-denominated liquidity fees into sealed LP (single-sided range vs paired add).

## 4. LP Adapter

**Status:** Early draft, implementable outline for Solidity architects and Solana program architects
**Related:** brief §5 Technical Architecture · multi-DEX factory (§8) · Fee Disbursement Contract (§6)

### 4.0 Non-negotiable safety principle (reaffirmed)

Always safest for deployer, community, and holders. Never weaken safety for convenience. **Never claim tokens are risk-free.**

### 4.1 Purpose

SafeSuperToken launches must leave liquidity **rug-resistant**:

| DEX shape | Safety model |
| :---- | :---- |
| **V2** (fungible LP tokens) | LP tokens **burned** to a dead address; irreversible. The simple EVM fallback. |
| **V4** (position NFTs) | Position held by an **immutable adapter** with **no withdrawal path**. The primary EVM venue. |
| **V3** | **Not used (Revised 2026-12-03).** See §8.1. |

V4 positions cannot be burned like V2 LP tokens. Safety shifts from "LP destroyed" to "adapter immutable, no way to extract principal."

### 4.2 V2 LP: burn model

* On V2 pool creation / seeding (including graduation from the curve), LP tokens transfer to a **dead address** (for example address(0) or the canonical burn address per chain).
* Burn is **trustless** and **irreversible**.
* Adapter / factory helper **only records** the burn tx for transparency / dashboard indexing; it does **not** custody V2 LP.
* **Guarantee:** no party, including the deployer, can recover V2 LP after burn.
* **OPEN:** exact dead-address convention per chain. Burn is same-tx as pool seed (**same-tx atomicity required at graduation**, §2.6).

### 4.3 V4 LP: immutable adapter custody *(Revised 2026-12-03)*

* Position **NFT** held by a dedicated **Liquidity Adapter**.
* Adapter **immutable** after deploy (§4.4).
* Safety model: **adapter immutable + no withdrawal path** (not "NFT burned").
* Why not burn: position NFTs encode tick range and liquidity; burning is not the V2 equivalent. Custody under a sealed adapter is the restrictive-safe substitute.
* **Revised 2026-11-20, Revised 2026-12-03:** the adapter **never reinvests**. **Reinvest** means the adapter itself harvests fees or compounds, migrates, or changes the position. **Deposit-only addition** is different and is allowed: the Fee Disbursement Contract may add assets to deepen sealed liquidity, and the adapter may only increase liquidity in the already-sealed position (same ticks, no withdrawal). The interface is in §4.5.

### 4.4 Immutability requirements

After construction, each adapter MUST satisfy:

| Requirement | Rule |
| :---- | :---- |
| No upgrade proxy | Implementation is the contract; **no** upgradeTo / UUPS / transparent proxy control. |
| No admin / owner key | **No** Ownable, **no** roles that can move the position. |
| No timelock escape hatch | **No** delayed admin path that eventually withdraws or transfers the NFT. |
| No extract-principal path | **No** function to transfer, withdraw, or reposition the held NFT. |
| Repositioning | Requires a **new** adapter deployment + new position; the **old** adapter stays sealed forever. Cost (gas / capital friction), not risk. |
| Parameters | **Constructor-only**; fully sealed after deploy. The only claim caller is the Fee Disbursement Contract address set in the constructor. |

**Rationale:** any owner, proxy, or "emergency withdraw" reintroduces deployer/rug surface and violates the non-negotiable principle.

### 4.5 Minimum interface

```solidity
// Illustrative; names may be adjusted; semantics are normative.

/// @notice Custody a newly minted / transferred V4 position NFT.
/// @dev After deposit, NFT must be owned by `address(this)` and never leave.
function deposit(uint256 positionId) external;

/// @notice View: held position metadata for dashboards / auditors.
function position()
    external
    view
    returns (
        address token0,
        address token1,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 chainId // or domain separator / registry id
    );

/// @notice Claim accrued trading fees ONLY; must never reduce principal liquidity.
/// @dev Callable only by the immutable Fee Disbursement Contract; see §5.
function claimFees(/* TBD */) external;

/// @notice Increase liquidity of the already-sealed position ONLY.
/// @dev Callable only by the immutable Fee Disbursement Contract. Must never
///      decrease liquidity, change ticks, or move the NFT. `minLiquidity`
///      is a required minimum-output; a zero or unmet minimum reverts.
function addLiquidity(/* amounts, minLiquidity, and other args TBD */) external;
```

**Deposit-only addition (Revised 2026-12-03):** this is the path that makes the "liquidity only grows" rule in §3.4 implementable.

* The FDC is keyless. **Anyone** may trigger FDC.addSealedLiquidity(), which spends accrued fee balances (the 0.30% liquidity fee and the non-creator share of collected trading fees) and calls the adapter (V4, or the Solana LP adapter in §4.9) or, on V2, adds to the pool and **burns** the new LP tokens to the dead address in the same transaction.
* The call requires a **minimum output** (minimum liquidity minted, or an equivalent floor). A zero minimum is rejected. Adds also stay **gas-aware** and inside the time-weighted price band (§3.4).
* The adapter function may **only add** liquidity to the existing sealed position. It must not withdraw, decrease, reposition, change tick range, or move the NFT.
* This is **not** reinvesting: the adapter has no harvest, auto-compound, or range-change logic. All routing and price guards live in the FDC. The adapter is a narrow, increase-only primitive.

### 4.6 Emergency pause: OPEN decision

| Option | Guidance |
| :---- | :---- |
| **Prefer omit** | Safest: no pause surface that could be framed as admin control. |
| **If included** | Time-bounded and **self-expiring** only; **never** indefinite; **never** moves funds or the NFT; may only freeze claimFees, not principal. **Never affects buys, sells, or transfers** (§1.3). Must justify against the non-negotiable principle in PR / audit notes. |

**Decision status:** **OPEN.** Default recommendation: **omit** unless a concrete fee-claim griefing case forces a self-expiring freeze.

### 4.7 Explicitly FORBIDDEN functions

Adapters MUST NOT implement (or inherit) any of the following or equivalents:

* withdraw / removeLiquidity / decreaseLiquidity that returns tokens to an EOA or admin
* transfer / safeTransferFrom / transferFrom of the held position NFT to any address other than irreversible burn (burn of NFT is **not** the V4 safety model; do not use as a "fix")
* setOwner / transferOwnership / grantRole / renounce that enables later control
* upgradeTo / upgradeToAndCall / proxy admin hooks
* reposition / migrate / sweep / rescueTokens / emergencyWithdraw of principal or NFT
* Any function that changes tick range or moves liquidity out of the sealed position to an external recipient
* Any reinvest / auto-compound logic inside the adapter (added 2026-11-20). Deposit-only addition via the FDC (§4.5) is not reinvesting.

**Allowed value surface (narrow, Revised 2026-12-03):** fee claim (§5) and deposit-only addLiquidity as specified in §4.5. Neither may reduce principal, change ticks, or move the NFT.

### 4.8 Normative checklist (architect)

* [ ] V2 path burns LP; adapter records burn only
* [ ] V4 path: NFT owned solely by adapter after deposit
* [ ] No proxy, owner, timelock, withdraw, NFT transfer, upgrade, reinvest
* [ ] Constructor params only; verified sealed on explorers
* [ ] Forbidden function list reviewed in audit scope
* [ ] Guarantees language used in user-facing docs (no "risk-free" claims)
* [ ] Fee claim: collect-only, Fee Disbursement Contract is the only caller, liquidity invariant (§5)
* [ ] Deposit-only addLiquidity: FDC-only on the adapter, anyone may trigger the FDC, required minimum output, increase-only, no reposition (V2: add and burn in the same transaction) (§3.4, §4.5)
* [ ] Reentrancy guards and checks-effects-interactions on every external call
* [ ] Solana LP adapter (§4.9): upgrade authority revoked; holds LP or the position NFT; deposit-only adds and FDC fee collection only; no withdraw, reposition, or compounding

### 4.9 Solana LP adapter *(added 2026-12-03)*

**Revised 2026-12-03.** Solana uses a first-party, keyless LP adapter program that mirrors the EVM adapter invariants in §4.3 to §4.7. Upgrade authority on this program is **revoked**. It holds the LP tokens or the position NFT. It allows **deposit-only adds** and **FDC fee collection** (or the Solana FDC equivalent). It **never** withdraws, decreases, repositions, or compounds. Raydium Burn & Earn is **never** used as the holder, because its Fee Key NFT is transferable and post-lock deposit-only adds are not a documented path.

The public pool, if any, sits in an established venue under the §8.0 rules. The adapter is the sealed holder in every case, including the own-AMM fallback.

## 5. Fee Claims

**Only** runtime value-extraction surface on the adapter. No pause (unless the OPEN self-expiring freeze), no admin, no principal withdrawal.

### 5.1 Principle

Safest for deployer, community, holders. **Fees may leave; principal never.** Never claim risk-free.

### 5.2 What may be claimed

Accrued **trading fees** on the held V4 position only (and, on Solana, on the position or LP held by the Solana LP adapter in §4.9).

**Not:** NFT · liquidity · underlying beyond uncollected fees · anything via decreaseLiquidity / burn / transfer.

### 5.3 Who may claim *(Revised 2026-11-20)*

* On the adapter, the V4 fee-collect path may be called **only** by the **Fee Disbursement Contract (FDC)**, whose address is set immutably in the adapter constructor. No other address can call the adapter's claim. The Solana LP adapter has the same FDC-only rule (§4.9).
* The FDC is a **keyless contract** (no multisig, no owner, no proxy). **Anyone** may trigger FDC.collect(), which then calls the adapter. No human is needed for fees to flow, and no lost key can strand them.
* Disbursement lives in the **FDC**, not the adapter (§6).

**Rationale:** a single known caller on the adapter keeps the claim surface narrow. Collecting does not swap, so the claim itself has no sandwich surface. Anyone can trigger the FDC, so there is no human dependency.

### 5.4 Dependency tradeoff *(Revised 2026-11-20)*

The trust assumption moves from human treasury governance to **FDC code correctness**. The FDC is immutable and keyless, so a bug in it cannot be patched. If the FDC were to fail, fees would stay uncollected in the position: principal is unaffected, but those fees could be unreachable. Mitigation: a minimal FDC, audit scope covering FDC + adapter together, invariant and fuzz tests.

### 5.5 Mechanism

* **V4 (Revised 2026-12-03):** forbid any decrease of liquidity, burn of the position, or the NFT leaving. Allow fee collection for **uncollected fees only**, msg.sender == FDC. Guard: liquidity before == after; the adapter remains the position owner; fee tokens only to the FDC. **OPEN:** hooks; prove collect cannot alter principal. There is no V3 collect path.
* **Gas-aware (added 2026-11-20):** FDC.collect() runs only when accrued fees exceed a gas multiple (value OPEN). Uncollected fees stay owed to the position; they are delayed, not lost.

### 5.6 Forbidden + guards

No decreaseLiquidity · no NFT leave · no recipient / FDC mutation · no rescue of non-fee balances · no non-FDC claim.

**Guards:** onlyFDC, liquidity invariant, NFT ownership, fee-only transfers to the FDC, reentrancy guard.

### 5.7 Open

V4 hook-safe collect · position-manager collect args · gas multiple for claims.

## 6. Treasury Disbursement: Fee Disbursement Contract (FDC)

**Depends:** LP Adapter Fee Claims (§5) · Birthday Boost B7 to B10 (§7) · brief
**Principle:** safest for deployer, community, holders. Never claim risk-free.

### 6.1 Single LP fee flow *(Revised 2026-11-20)*

| Input | Route |
| :---- | :---- |
| 0.30% liquidity fee | Protocol-owned liquidity (§3.4). No creator share. |
| Adapter-earned trading fees (collected via §5) | FDC pays the **declining Creator Fee Window share** (§6.2) to the creator payout address; **the rest is added back into sealed liquidity**. |

The adapter never reinvests; all routing logic lives in the FDC. Leftover amounts that cannot be added in one pass stay in the FDC for the next pass; nothing is stranded.

### 6.2 Creator Fee Window

*Time-limited declining share of collected LP fees to the deployer. Not the buy/sell Creator tax (F1). Do not conflate with Birthday Boost (§7).*

**Proposed safe defaults (OPEN to lock):**

| Parameter | Default |
| :---- | :---- |
| Window | **6 months** |
| Taper | **Monthly**, reaching **0%** by end |
| Immutability | **Hard-coded in the FDC** at deploy; **no extension** without a **new** deployment |
| Start | Launch, graduation, or first collect (**OPEN**) |
| End | Window close: deployer **0%**; sealed liquidity / community **100%** of this LP-fee flow |

**Safety:** deployer incentive without permanent extraction; the community eventually gets **100%** of this fee flow. **Not risk-free.**

**OPEN:** monthly % table · t0 share · whether F1 also time-boxes or stays perpetual · start trigger.

### 6.3 FDC properties *(Revised 2026-11-20, replaces "CTO-ready multisig treasury")*

* **Keyless:** no multisig, no owner, no proxy, no admin. **No multisig anywhere** in the design.
* Sole caller of the adapter's claim (§5.3); anyone may trigger it.
* Transparent, on-chain, hard-coded disbursement.
* The CTO owner has **no authority** over the FDC; the owner's only power is changing the creator payout address behind a timelock (G5).
* Payout rail: ETH to the creator payout address (§3.1).

### 6.4 Separation from Birthday Boost

|  | Source | Shape |
| :---- | :---- | :---- |
| **Creator Fee Window** | Collected **LP** fees (via FDC) | Time-limited, declining |
| **Birthday Boost (Creator)** | **Platform** fee 0.20%, above the T1 floor, inside 48h windows | Quarterly ladder / Veteran |
| **Birthday Boost (Holder)** | Pre-funded fee slice (B15) | Per-lot anniversary |

Do **not** merge accounting or eligibility.

### 6.5 Open flags

Window/taper math · start trigger · F1 vs LP-window · gas multiple · TWAP band for liquidity adds · Boost vesting durations (TBD).

## 7. Birthday Boost and Governance

*Longevity reward, separate from the Creator Fee Window (§6.2) and from sell friction. Brand default: safest-for-investor. Early-stage, subject to change.*

### 7.1 Holder Boost (per-lot)

| ID | Decision | Why |
| :---- | :---- | :---- |
| **B1** | Each buy lot has its own **1-year anniversary**; eligible to claim Boost on that date. | Longevity attaches to the purchase, not a shared wallet cliff. |
| **B2** | Claim window **48 hours**. **Revised 2026-11-20:** the 24h sale window no longer exists (L3), so the comparison is dropped; an unclaimed Boost after the window goes to the single forfeit destination (§3.3). | Genuine holders get time; nothing is stranded. |
| **B3** | Selling **any** amount of that lot during its open claim window **forfeits that lot's Boost entirely** (to T1, §3.3). Selling before the window opens follows §2.1 items 5 to 7. | Kills bot harvest-and-dump. |
| **B4** | At most **one lot claimed per block per wallet**. | Prevents sweeping all matured lots in one tx. |
| **B5** | Claims use **commit-reveal**. A commit not revealed in time is forfeited to T1 (timing inside the 48h window OPEN). | Prevents front-running of Boost claims. |
| **B6** | Friction only for gaming paths; none for genuine holders. | Keep the longevity hook attractive. |
| **B15** | *(added 2026-11-20)* Holder Boost is funded from a **set, pre-funded fee slice** accrued before claims (slice and payout asset OPEN). **Never minted.** | Boost cannot inflate supply or promise unfunded rewards. |

### 7.2 Creator Bonus (Platform Fee redirect)

| ID | Decision |
| :---- | :---- |
| **B7** | **Revised 2026-11-20:** the Platform Fee redirect to the creator applies **only during each quarterly 48h anniversary window**; outside the windows the Platform fee goes to the platform and the T1 slice. Ladder inside windows: **Q1 +0.05%**, **Q2 +0.10%**, **Q3 +0.15%**, **1yr +0.20%**, then **Veteran Status** keeps the 1yr level each quarterly window. The redirect never reduces the **T1 floor** (§3.3); if the floor is non-zero, the 1yr / Veteran redirect is 0.20% minus the T1 floor. |
| **B8** | Real **on-chain interaction** and **self-advertising** qualifiers required each quarter. |
| **B9** | Failed qualifiers forfeit that quarter's bonus to the **T1 treasury** (single destination, Revised 2026-11-20). Veteran status **pausable/revocable** for prolonged inactivity. |
| **B10** | Creator bonus **vests separately**, never immediately liquid, **no compounding** with holder cooldown. Only the **current quarter** is at risk for inactivity, not unvested future bonuses. |

**Ladder (reference, inside 48h windows only):**

| Milestone | Platform share during window | Creator Bonus during window |
| :---- | :---- | :---- |
| Standard | 0.20% | +0.00% |
| Q1 (3 Mo) | 0.15% | +0.05% |
| Q2 (6 Mo) | 0.10% | +0.10% |
| Q3 (9 Mo) | 0.05% | +0.15% |
| Birthday (1 Year) | T1 floor only | +0.20% minus T1 floor |
| All Future Quarters (Veteran) | T1 floor only | +0.20% minus T1 floor |

Outside the 48h windows, the full 0.20% Platform fee stays with the platform and T1.

### 7.3 Creator engagement tracking

| ID | Decision |
| :---- | :---- |
| **B11** | Creator proves activity via **on-chain functions** each quarter (for example recordMarketingAction, postUpdate, minimum self-generated tx volume). Contract counts only **on-chain commitments**. |
| **B12** | Qualitative gates: minimum unique counterparties, minimum LP depth, compounding reputation score. Spamming functions without substance **fails**. |
| **B13** | Failed qualifiers forfeit that quarter to the T1 treasury; Veteran pausable (reaffirms B9). |
| **B14** | Explore **SaaS social engagement attestation** (Hootsuite-style) issuing on-chain cryptographic attestations; see §7.5. |

**OPEN (engineering):** exact engagement metrics and vesting durations. Attestation architecture, anti-gaming, and privacy flagged for deeper design.

### 7.4 Operational Governance (CTO Ready)

*Reconciles brief "Owner" powers with the keyless design.*

| ID | Decision |
| :---- | :---- |
| **G1** | **Voting-based CTO handoff:** no single wallet can seize ownership. Community votes on a successor wallet. |
| **G2** | Candidates campaign via the platform social engagement tool; **attested** actions feed a **credibility score** visible to voters. |
| **G3** | **Anti-whale voting:** prefer **quadratic** or **snapshot-weighted** voting where only **long-term holders** (TWAB, plus a minimum holding age) get full power. Avoid pure token-weighted voting. **Revised 2026-11-20:** no identity tracking exists, so the design does **not** claim Sybil resistance (see W4). |
| **G4** | **Revised 2026-11-20:** a new owner gains **no authority** over the T1 treasury or the FDC; both stay keyless with the circuit breaker intact. No clean slate, no day-one drain. |
| **G5** | **Revised 2026-11-20:** the owner's **only** power is changing the **creator payout address**, behind a **timelock** (duration OPEN). The autoSwap toggle is removed (fixed false, §3.1). Bridge additions are **not** an owner power: they need a **supermajority vote plus a timelock** (§8.4). **No permanent backdoor.** |
| **G6** | Brief "owner can redirect fees" and "no human key" reconciled: the owner **exists** but is **democratically installed**, **timelocked**, and limited to the creator payout address. Holder funds, principal, T1, and FDC have no human key. |

**OPEN (engineering):** voting mechanics (quadratic vs snapshot), quorum thresholds, vote duration, supermajority level, timelock durations.

### 7.5 SaaS Marketing Utility *(exploratory / early-stage, not a commitment)*

**Concept:** built-in social media management and engagement tool for token creators. Creators schedule/post through the platform; the platform tracks genuine engagement and issues **on-chain cryptographic attestations** that feed Birthday Boost creator qualification. Qualifying activity must be **attested**, not self-reported.

**Value:** turns a safety gate into a tool creators want; keeps tokens visible. **Revised 2026-11-20:** it reduces reliance on outside verifiers, but the **platform itself acts as the attester**, which is a trust assumption, not trustless.

**Open questions (flagged, not decided):**

* (a) Must social actions originate through platform tools, or verify external posts via API?
* (b) Anti-gaming against fake engagement farms?
* (c) Free feature or paid tier?
* (d) Privacy: does attesting expose creator identity?

*No implementation detail; concept + open questions only. See also B14.*

### 7.6 Genesis Platform Community Token *(added 2026-12-25)*

**Principle ("eat your own cooking"):** TheSafe.st does **not** launch a separate, looser-rule utility or financing token with team token allocations, weakened lockups, or bypassed whale walls. If the platform launches a native community and governance token, it launches as the **Genesis SafeSuperToken** (Token #1 on audited Base Mainnet) directly through the same immutable factory under the exact same protocol invariants as every third-party launch: zero team pre-mint, 1% per-chain whale wall (W1), recommended 7-day lot lockup (L1), sealed Uniswap V4 liquidity (§4.3), ETH-denominated creator fees (0 to 2%, §3.1), on-chain quarterly `BoostVault` accountability (§7.2, §7.3), and TWAB-weighted `CTOGovernor` handoff rules (§7.4).

**Aligned funding without token dumping:** Ecosystem and ongoing development inflows from the Genesis token come strictly from ETH-denominated creator trade fees and the time-limited Creator Fee Window (§6.2), never from holding or selling a team token allocation into holders.

**Governance scope (strict boundary):** Platform governance leverages long-term **TWAB tenure** (matching §7.4 G3) to mitigate flash-loan and last-minute whale capture, and applies **only** to additive platform-level surfaces:

* **Ecosystem growth and grants:** directing ecosystem ETH budgets toward security audits, creator grants, community growth campaigns, and tooling integrations (never drawing from any launched token's T1 treasury or LP).
* **Roadmap and expansion signaling:** prioritizing which candidate chains undergo the §8.0 eligibility review next, which §7.5 SaaS marketing and attestation features are built first, and opt-in future factory versions (such as a deferred LotBridge, §8.4).
* **Platform utility perks:** TWAB-gated access, credits, or fee tiers for off-chain creator tools (§7.5) and community governance initiatives.

**Non-governable invariants:** Genesis token governance has **zero authority** over any deployed SafeSuperToken, bonding curve, sealed LP adapter, Fee Disbursement Contract, T1 autonomous treasury, locked fee rate, or the buys-never-closed rule (§1.2, §1.3, §4.4, §8.5). Every token launched on TheSafe.st remains 100% sovereign and immutable.

**Canonical v1 chain anchor:** Because v1 uses separate per-chain supply with no bridging (§8.4), Genesis platform governance is anchored canonically on **Base** (§1.5) in v1 so voting never depends on cross-chain messaging or oracles. Any later sibling deployment on another admitted chain is tracked via the SiblingRegistry (§8.7).

**Compliance and risk:** The Genesis token is **not** risk-free and carries full market, liquidity, and smart-contract risk (§9.2). It is positioned for community governance, ecosystem growth, and platform utility, never as a risk-free asset or a passive profit-sharing or dividend instrument (§9.3).

**Live v1 Genesis record & v1.1 permissionless migration (Revised 2026-12-28):** The Genesis platform token (`TheSafest` / `$SAFEST`) launched on 2026-12-26 as Token #1 on Base Mainnet (`8453`) and Robinhood Chain (`4663`) at identical CREATE2 address `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` (0 ETH fair launch, Standard V4 curve, 7-day lockup, 1% / 1% ETH creator fees routed to the 2-of-3 `PLATFORM_TREASURY` Safe `0xB789835b1346554b9704BB82a1AeB013FA67AAE7`; see `docs/GENESIS_TOKEN_CHARTER.md`). For v1.1 on Base (`8453`), `TokenFactory.launchMigrationSuite` deploys an immutable, keyless `BurnToClaimMigration` vault alongside the v1.1 `$SAFEST` suite so Base v1 holders can burn v1 `$SAFEST` and claim v1.1 `$SAFEST` 1:1 on-chain with zero admin keys, zero off-chain snapshots, zero expiration deadline, immediate sellability on claim (no fresh lockup), and an on-chain pre-launch cutoff cap preventing post-launch arbitrage. Migration vault funding is strictly bounded to the 25% graduation burn reserve (`250,000,000` tokens max), leaving the 50% bonding curve (`500M`) and 25% sealed LP (`250M`) untouched. Existing v1 `$SAFEST` markets on Base and Robinhood Chain remain immutable and keep trading normally.

## 8. Multi-DEX Factory

*From brief §5 Technical Architecture + LP Adapter per-chain deployment.*

### 8.0 Target chains and eligibility (added 2026-12-03, Revised 2026-12-03)

Target launch chains: **Base**, **Robinhood Chain**, and **Solana**. A chain is **admitted only at the factory level**, never by an owner power. Admission requires a passing review against the matching profile below. Until a chain passes, the factory must not enable launches on it.

**Robinhood Chain facts used in this revision** (not a substitute for the checklist): official docs describe it as a permissionless, Ethereum-compatible Layer-2, built on Arbitrum Dedicated Blockchains, and as an Arbitrum Nitro Layer-2, with ETH as the gas token and full EVM compatibility (Solidity and Vyper deploy without modification). Official docs do not use the product name "Arbitrum Orbit." Uniswap Labs (2026-07-02) states that Uniswap v2, v3, v4, and UniswapX are live on Robinhood Chain, chain ID 4663; the official Uniswap v4 deployment list includes that chain. **Revised 2026-12-03:** TheSafe.st uses V4 as the primary venue and V2 as the fallback; it does **not** use V3, even though V3 is live on that chain (§8.1). Official docs on differences from Ethereum: block.number returns an estimate of the Ethereum L1 block number and must not be used as a per-block counter (use ArbSys.arbBlockNumber()); transaction ordering is first-come, first-served by sequencer arrival time; sequencer-level screening can exclude a transaction associated with a sanctioned address. On 2026-12-03, eth_getCode against the public RPC (https://rpc.mainnet.chain.robinhood.com, eth_chainId = 0x1237 = 4663) showed the canonical Arachnid deterministic CREATE2 factory at 0x4e59b44847B379578588920cA78FbF26c0B4956C with the known 69-byte runtime.

#### EVM profile (Base, Robinhood Chain)

A chain must have all of the following:

1. **V4 or equivalent:** Uniswap V4, or another DEX whose hooks (or equivalent) support the opening-phase protections and ETH-side fee capture (§2.5, §3.1). **Revised 2026-12-03:** Uniswap V4 is the **primary** venue; Uniswap V2 with burned LP is the simple fallback; **V3 is not used** (§8.1).
2. **Deterministic same-address deployment:** CREATE2 (or equivalent) so the token, adapters, FDC, T1, and curve can share one address on every admitted EVM chain (§8.2). The canonical factory used for this must be verified on-chain before admission.
3. **Cross-chain (Revised 2026-12-03):** v1 has **no bridging**. Each admitted EVM chain has its own mint, liquidity, treasury, and FDC. A later LotBridge, if any, must carry original lot timestamps (L5) or it is not eligible (§8.4).
4. **Documented review of block time and transaction ordering** for the §2.5 caps, including how "a block" is measured on that chain.
5. **Whale wall scope (Revised 2026-12-03):** the whale wall is **per chain** (1% of that chain's total supply). This §10 blocker is **resolved**. There is no bridge in v1. A later move to unified supply would reopen this decision (§10).

**Status notes:**

* **Base** is an OP-stack L2 in the Superchain and is the first launch chain. Uniswap V4 is the intended hook surface there. The block-time and ordering review is still required before cap values are locked.
* **Robinhood Chain:** Uniswap V4 is live (facts above), so the hook surface exists. The block.number pitfall and first-come, first-served sequencing are recorded in §2.5. The canonical CREATE2 factory was verified on-chain on 2026-12-03 as noted above. Native Superchain interop does **not** apply (this is an Arbitrum Nitro L2, not an OP-stack chain). **Revised 2026-12-03:** v1 has **no bridging** between Base and Robinhood Chain; each chain's supply is separate.

#### Solana profile (SVM)

Solana is a target, not an automatic admit. Each EVM safety invariant must hold with an SVM equivalent, or that invariant is not met and the chain is not admitted. The following are **requirements**, not claims that the pieces already exist:

1. **Transfer enforcement:** a Token-2022 transfer hook, or an equivalent program-enforced transfer path, that enforces the whale wall (W1, W2) and lot rules (lock, friction, lot-cap behavior in §2.3 and §2.4) on every transfer, including DEX and program transfers. A mint that can be moved through a path that skips the hook does not pass. **Revised 2026-12-03:** the TransferHook is **never dropped to get listed**. The mint must have **no PermanentDelegate** and **no freeze authority**.
2. **Lot accounting:** lot records live in program-derived addresses (PDAs) with **bounded compute** per instruction, matching the bounded-storage and bounded-sell rules in §2.4. A sell must not exceed transaction compute limits.
3. **Fees and liquidity (Revised 2026-12-03):** sealed liquidity is always held by **our own keyless Solana LP adapter**, with upgrade authority revoked (§4.9). The adapter holds the LP or the position NFT, allows deposit-only adds and FDC fee collection, and never withdraws, repositions, or compounds. Protocol-owned liquidity only grows. Adds are keyless, callable by anyone, and require a minimum output, matching §3.4 and §4.5.
   1. **Preferred public venue:** Orca Whirlpools V2 paired with WSOL. It is used **only after** Orca issues a TokenBadge, a live mainnet Jupiter quote for the hooked mint succeeds, and hook remaining accounts fit within Solana transaction size limits. Orca's program remains upgradeable; that residual risk is disclosed in §9.2.
   2. **Backup public venue:** Raydium CPMM or full-range CLMM, only if Raydium registers the mint and Jupiter routes it. **Never** use Raydium Burn & Earn as the holder.
   3. **Fallback:** our own immutable AMM plus a first-party dashboard swap, if Orca or Jupiter does not accept the hooked mint. The tradeoff is weaker Phantom and Jupiter discovery until Jupiter integrates our program.
   4. Do **not** use Meteora Dynamic Bonding Curve (it takes hook authority and revokes the hook at graduation) or Raydium LaunchLab (it will not create or accept a TransferHook base mint).
   5. A third-party venue program may remain upgradeable. Our adapter and token programs must still have upgrade authority revoked. Venue upgrade risk is a residual, not a reason to drop the hook.
4. **Immutability:** the token program, fee and liquidity program, and related programs must have **upgrade authority revoked** (immutable programs), mirroring the no-proxy, no-admin rule (§4.4, §8.5).
5. **Native-asset fee path (Revised 2026-12-03):** collect fees in **WSOL** and unwrap to SOL, with no swaps inside transfers, matching §3.1. Token-side fees are handled later by a swap that has a **required slippage limit**. Exact token-side fee-swap details remain OPEN (§10).
6. **Opening-phase caps:** a documented review of slot time, scheduling, and transaction ordering for the §2.5 caps, including what "one buy per wallet per block" means in slots.
7. **Cross-chain (Revised 2026-12-03):** v1 has **no bridging**. The Solana mint is a **separate supply** with its own liquidity, treasury, and fee program. A later LotBridge, if any, must carry original lot timestamps or it is not eligible (§8.4).
8. **Whale wall scope (Revised 2026-12-03):** **resolved:** the whale wall is **per chain**, including on Solana, because v1 has no bridging. **Bonding curve (Revised 2026-12-03):** Solana uses **our own immutable bonding curve** with virtual reserves and atomic graduation, at parity with §2.6. It is **not** Meteora DBC and **not** Raydium LaunchLab (see item 3). Curve shape, virtual reserve size, and the graduation threshold remain OPEN, as on EVM. The Solana W2 design is **OPEN** (§10).

No owner power may admit Solana, or any other chain.

### 8.1 Multi-DEX launch (V4 primary, V2 fallback) (Revised 2026-12-03)

The Factory supports graduating to more than one DEX shape to capture liquidity, with a fixed EVM venue set.

* **Revised 2026-12-03, EVM venues:** **Uniswap V4** is the **primary** venue (hooks for opening-phase caps and ETH-side fee capture, §2.5, §3.1). **Uniswap V2** with burned LP is the **simple fallback**. **Uniswap V3 is not used.** V3 has no hooks, so those protections would be lost, and it would add a third audited code path. V3 would only matter on a chain without V4, and both Base and Robinhood Chain have V4.
* **Revised 2026-12-03, Solana venues:** our own immutable bonding curve and Solana LP adapter are required. Orca Whirlpools V2 (WSOL) is the preferred public pool after a TokenBadge and a live Jupiter quote; Raydium CPMM or full-range CLMM is the backup after mint registration and a Jupiter route; our own immutable AMM plus a dashboard swap is the fallback. Details are in §8.0 and §4.9.
* **Adapter Pattern (EVM):** the token interacts with generic ILiquidityAdapter contracts, allowing Uniswap V4 integration without token code changes. Solana uses the §4.9 program equivalent; it is not an EVM adapter.
* **Revised 2026-11-20 (auto-compounding removed):** adapters do **not** harvest or reinvest. Liquidity growth comes from the FDC (or the Solana program equivalent) adding the liquidity fee and the non-creator share of trading fees to sealed liquidity (§3.4, §4.5, §6.1); principal never leaves.
* **Buy / sell detection (OPEN):** the V4 PoolManager is shared by all pools. Whether fees are taken in the token or in a V4 hook must be settled and tested against real routers. V2 fee-on-transfer handling remains OPEN. The Solana venue equivalent follows §8.0 and §3.1.

### 8.2 Per-chain / multi-DEX adapter deployment (Revised 2026-12-03)

* One adapter deployment per **(chain, DEX version)** pair on **EVM** chains (for example Base + Uniswap V4, Robinhood Chain + Uniswap V4).
* A **factory** creates adapters (and may wire SafeSuperToken launches to them) but **retains no control** afterward.
* Each adapter is **independently immutable**.
* **Same address on every admitted EVM chain** (deterministic deployment), so users target one address (added 2026-11-20; **Revised 2026-12-03:** this rule is **EVM only**. Solana addresses are a different address space and cannot match. v1 has no bridging, so a shared EVM address is for recognition and sibling verification, not for a canonical bridge). Official siblings, including Solana addresses, are recorded in the SiblingRegistry (§8.7).
* Solana deploys a separate program set under §8.0. The factory, or its SVM equivalent, retains no control afterward.
* **OPEN:** registry / discovery of adapters (and Solana program addresses) for the dashboard. Official sibling deployments themselves are recorded in §8.7; this flag is about adapter and position discovery, not the sibling list.
* **OPEN:** one adapter holds multiple positions vs one-position-per-adapter. **Safest default: one sealed position per adapter** (minimize blast radius and interface complexity).

### 8.3 Rug-resistant liquidity ownership (summary)

| Pool type | Model |
| :---- | :---- |
| **V2** | LP tokens burned (address(0) / dead address). Simple EVM fallback. |
| **V4** | Immutable Liquidity Adapter holds the position NFT; no withdraw; fee claim and deposit-only addLiquidity only via the FDC (§4.5, §5). Primary EVM venue. |
| **V3** | **Not used** (§8.1). |
| **Solana** | Keyless Solana LP adapter holds the LP or position NFT, same sealed rules (§4.9, §8.0). |

### 8.4 Omnichain / bridge (Revised 2026-11-20, Revised 2026-12-03)

* **Revised 2026-12-03:** v1 and the first architecture pass use **separate supply per chain**, with **no bridging**. Each admitted chain (Base, Robinhood Chain, and Solana once admitted) has its **own mint, liquidity, treasury, and FDC** (or the Solana program equivalents). Tokens on one chain cannot be burned and minted on another in v1.
* **Revised 2026-12-27 (v1.1 single-chain scope):** v1.1 restricts launches to a **single chain** (1,000,000,000 supply on one chosen chain) until an audited, keyless LotBridge exists. This eliminates unbridged multi-chain supply duplication across separate markets. Documented fallback if dual-chain launches are ever enabled before an audited bridge exists: 500,000,000 supply per chain. Existing v1 tokens remain untouched on the v1 factory.
* **Whale wall (Revised 2026-12-03):** **per chain**, as 1% of that chain's total supply (§2.2). This §10 blocker is **resolved**. A cross-chain wall would need messaging or an oracle, could revert or delay buys if that path lagged (conflicting with §1.3), and is evadable by wallet splitting; it also cannot link SVM and EVM wallets. The per-chain wall is enforced locally on every transfer-in, with no external dependency. Independent supply and liquidity mean a dump on one chain only affects that chain's pool. See the rationale in §2.2. Copycat and identity risk are handled by the sibling registry (§8.7).
* If a holder wants the same project on another chain, they sell on the origin chain and buy on the destination chain. That buy is a **new lot** with a **new timestamp**. It does not move or inherit the origin lot (L5 applies to transfers, and to any later bridge; it does not apply to a fresh buy).
* **Future LotBridge (deferred):** a first-party TheSafe.st LotBridge may be considered only **after the core contracts are audited and live**. If built, it must be an **immutable, keyless, rate-limited factory component** that uses **only a native verification layer that actually exists for the route**. It must carry original lot timestamps (L5). It must **never** use a TheSafe.st validator set. A custom validator set is rejected because bridges are historically the largest source of loss of funds (for example Ronin about $624M, Wormhole about $326M, Nomad about $190M).
* **If a LotBridge is later added:** the bridge set is **fixed at launch** or extended **only by supermajority vote plus a timelock**. Never an owner power. **Per-bridge mint rate limits** cap damage from a bad or compromised bridge. Prefer native Superchain interop where it actually exists for the route. Robinhood Chain is an Arbitrum Nitro L2 and does not use Superchain interop. Bridge receipts must not revert into a stranded state; whale-wall excess on a receipt is handled by W2, not by revert. A later move to **unified supply** would **reopen** the per-chain whale wall decision (§10).
* Admitting a chain is a factory-level eligibility decision (§8.0), not an owner power.
* Bridge / cross-chain risk is **out of scope** for the adapter's seal; see residual risks (§9).
* An optional later Relay on-ramp in the dashboard is **not** a token bridge (§8.6).

### 8.5 Token contract properties (added 2026-11-20)

* The SafeSuperToken is **non-upgradeable** (no proxy). On Solana, the equivalent programs must have **upgrade authority revoked** (§8.0).
* The only owner power is the timelocked creator payout address (G5).
* Plain ERC-20 transfers **to protocol addresses** (token contract, adapters, FDC, T1, curve, burn address) **revert**; those contracts receive tokens only through their own functions. This prevents user mistakes that would strand tokens.
* **Reentrancy guards** and the **checks-effects-interactions** order on every external call; no external calls inside transfers.

### 8.6 Dashboard ("The Control Center"): context

Standard wallets cannot visualize SafeSuperToken time-locks. The dashboard (a separate, later build) surfaces:

* **SafeView:** locked vs. sellable lots, decaying friction, Boost windows
* **Whale Watch:** remaining buy capacity before the 1% per-chain whale wall (0.5% in the opening phase)
* **Verified sibling badge (Revised 2026-12-03):** official deployments recorded in the SiblingRegistry show a **verified sibling** badge. Anything else using the same name or ticker is labeled **unofficial** (§8.7).
* **Per-chain stats (Revised 2026-12-03):** each chain shows its own liquidity, holders, whale-wall status, and lock data. The dashboard must not present aggregated metrics that would let a thin chain borrow credibility from a strong one.
* **Creator Earnings:** ETH earned; claim with a slippage limit
* **Warnings:** price impact before each buy; before any sell that would forfeit Boost; and **on-chain bundling warnings (added 2026-12-27)** flagging token pages when multiple wallets buy near the per-tx cap within minutes (informational only; buys and sells remain open).
* **Unlock tracker & opt-in XMTP alerts (added 2026-12-28):** the sell panel reads on-chain lock buckets directly (with API fallback) to show unlocked vs. locked amounts with local-time countdowns and blocks accidental sells past unlocked balances. Holders may optionally sign an EIP-191 opt-in to receive plain, link-free XMTP DMs from the verified TheSafe.st sender when tokens unlock (opt out anytime; wallets that do not opt in are never messaged).
* **One-screen instant launch & admin-free listing kit (added 2026-12-28):** `/launch` defaults to safe v1.1 parameters in a single screen with zero curve-skipping and an optional customize drawer; the API indexes `TokenCreated`, validates and strips creator-signed logos into 256x256 PNGs, publishes a monotonically versioned Uniswap-format `tokenlist.json`, and every token page exposes a copyable Submission Kit for GeckoTerminal, BaseScan, and Blockscout (zero auto-submitting).
* **Revised 2026-12-03: optional Relay on-ramp (later).** After the dashboard exists, it may offer a **Relay** (https://relay.link/) cross-chain funding and buy on-ramp. The user deposits a supported asset (for example ETH, USDC, or SOL) on another Relay-supported chain; a solver funds a **normal home-chain buy**. The user receives a **fresh lot** with a **new timestamp**. This is not a token bridge and does not move origin lots.

Rules for that on-ramp:

* Relay **must never** have mint rights, **must never** sit on any allowlist, and **must never** be the only buy path.
* A **direct same-chain buy path must always exist** (§1.3). A Relay outage, solver failure, refund failure, or address screening must not close buys.
* Residual risks of this optional path are disclosed in §9.2.
* Adapter registry discovery for the dashboard remains **OPEN** (§8.2). Official sibling lookup uses the SiblingRegistry (§8.7). A public, read-only verification page and API, which must read only from on-chain state, is an integration goal for scanners and wallets, not a promise that those parties will consume it (§8.7, §10).

### 8.7 Sibling registry and anti-impersonation (added 2026-12-03)

**Revised 2026-12-03.** Official multi-chain deployments of the same launch are recorded on-chain so copycats and unofficial mints can be distinguished from verified siblings. This does not unify supply, liquidity, or the whale wall (§8.4).

* **Same CREATE2 address on admitted EVM chains.** The official token, and the related EVM contracts that share the same-address rule (§8.2), deploy to one address on Base, Robinhood Chain, and any later admitted EVM chain. A different address using the same name or ticker is not an official sibling.
* **SiblingRegistry.** An on-chain registry, part of the factory, records each launch's official deployments per chain, including the Solana mint and program addresses. **Only the factory can write to it.** Entries are **append-only and immutable**. There is **no admin**, no edit, and no delete.
* **Expansion to a new chain** is a deliberate act initiated by the launch's **original deployer wallet** and recorded in the registry.
  * **EVM:** one original EVM deployer wallet covers both Base and Robinhood Chain, and later admitted EVM chains. The launcher does not need a separate deployer key per EVM chain.
  * **Solana:** EVM and Solana keys differ, so the Solana mint must be linked explicitly. Two options are documented; the exact mechanism is **OPEN** until contract architecture (§10). Both options require **replay protection** and **cross-chain domain separation**.
    * **Preferred (B):** the original EVM deployer signs an EIP-712-style typed message (domain, chain IDs, launch ID, Solana mint, nonce, expiry). The Solana-side factory verifies it using the secp256k1 recover syscall. **Anyone may submit the message and pay the fee**, so the launcher only needs the original EVM wallet. The reverse link (Solana mint back to the EVM launch) is recorded too.
    * **Fallback (A):** the launcher connects a Solana wallet once, and that wallet signs a reverse link that the factories record.
* **Dashboard:** official siblings show a **"verified sibling"** badge. Anything else using the same name or ticker is labeled **unofficial** (§8.6).
* **Public verification page and API (Revised 2026-12-28, live on EVM):** Live at `https://thesafe.st/verify` and `GET https://api.thesafe.st/api/v1/verify/{chain_id}/{address}` (plus cross-chain `GET /api/v1/verify/{address}` and OpenAPI 3.1.0 at `/api/v1/verify/openapi.json`). Reads strictly from live EVM RPC state via `Multicall3` with zero database reads, querying every deployed protocol version's `SiblingRegistry` newest-first so both v1 and v1.1 tokens verify seamlessly side by side. Consumption by third-party scanners and wallets remains an integration goal, not a guarantee.
* **Honest per-chain stats.** Each chain shows its own liquidity, holders, whale-wall status, and lock data. The dashboard must not present aggregated metrics that would let a thin chain borrow credibility from a strong one.

## 9. Plain-Language Guarantees + Residual Risks

### 9.1 What the design enforces (by code, subject to §9.2)

* **Buys are never closed, paused, or blocked** by any protocol mechanism; only buy size can be capped (§1.3, §2.5).
* **V2:** once LP is burned to the dead address, it cannot be recovered by deployer, factory, or holders.
* **V4:** once the position NFT is deposited into the adapter, **LP is sealed; the seal cannot be broken by anyone, including the deployer.** (A contract bug is still a residual risk; §9.2.) There is no V3 path (§8.1).
* **Solana LP adapter:** once LP or the position NFT is held by the keyless Solana adapter (§4.9), principal cannot be withdrawn. A program bug is still a residual risk (§9.2).
* The factory may *create* adapters and **write sibling-registry entries** (§8.7), but **retains no control** over adapters after deploy. Registry entries cannot be edited or deleted.
* No upgrade proxy on the token, curve, adapters, FDC, or T1. On Solana, upgrade authority on the equivalent programs is revoked. No multisig anywhere. No timelock that eventually unlocks principal.
* Fee claim: collect-only, FDC-only caller, liquidity invariant. **Fees may leave; principal never.**
* Fee rates and safety limits are locked at launch: no setFees, no tax hikes. Supply can grow only through capped W2 mints.
* After a lot's lock ends, it stays sellable; no relock.
* Every forfeit or unclaimed value goes to the T1 treasury; nothing is designed to be stranded.
* Creator Fee Window (when locked): time-limited declining LP-fee share; the community eventually gets **100%** of that flow.
* Autonomous per-token treasury (T1 to T5): no creator or owner control; circuit breaker math-triggered and limited to treasury outflows; pre-coded actions only.

### 9.2 What is NOT guaranteed

* Tokens are **not** risk-free. **Never claim risk-free.**
* **Market risk:** a token's market value can go to zero, and buyers can lose what they paid. Thin markets can mean slow or costly exits. A creator can walk away.
* **Sybil / multi-wallet risk (W4, Revised 2026-12-27):** Sybil buying across many coordinated wallets can be **slowed and surfaced, not stopped**. v1.1 raises bundling cost via a curve-sold opening phase (caps stay active until 25% of the curve, 125M tokens, is sold), velocity-scaled lockups (stretching rapid bursts up to 14 days), a smaller 50% curve supply share (with 25% sealed LP and 25% atomic graduation burn), and on-chain bundling warnings on token pages. Even with these controls, determined actors can still split capital across wallets, and tokens remain rug-resistant by verifiable on-chain design rather than risk-free.
* **Bonding curve and migration risk:** the curve holds all ETH until graduation, and graduation is a risky moment (sniping, migration bugs).
* **Pool risk:** impermanent loss, fee tier / tick-range underperformance, AMM insolvency or halt.
* **Oracle / manipulation risk:** paths that use prices (circuit breaker, liquidity adds, buybacks) use the pool's own time-weighted data, which reduces but does not remove manipulation.
* **Contract bug risk:** bugs in token, curve, adapter, factory, FDC, T1, or AMM can still cause loss. Immutable contracts cannot be patched; audits, invariant tests, and fuzzing reduce but do not erase this.
* **Bridge / cross-chain risk (Revised 2026-12-03):** v1 has **no bridging** and no first-party LotBridge, so this risk is not in the token's mint path in the first architecture pass. If a later LotBridge is added, it remains out of scope for the adapter's seal; rate limits cap but do not remove it. A missing or untrusted timestamp-carrying path means no bridging, not a weaker bridge. Historical bridge failures (Ronin, Wormhole, Nomad, and others) are why a TheSafe.st validator set is rejected and why a LotBridge is deferred (§8.4).
* **External on-ramp risk (added 2026-12-03):** an optional later Relay (or similar) dashboard on-ramp is not a token bridge and has no mint rights (§8.6). Residual risks include solver non-fill or delay, refunds that deduct gas or that fail when the refund cannot cover gas, address screening that can block a quote or an automatic refund, and Relay's Security Council, a third-party multisig that can halt withdrawals. This path must stay optional. A direct same-chain buy must always remain available (§1.3).
* **Sequencer / chain risk:** L2 sequencer outages, reorgs, or chain-level failures.
* **Chain and admission risk (added 2026-12-03):** safety features that depend on hooks, block timing, bridges, or deterministic deployment can fail or behave differently on a new chain. A chain that has not passed §8.0 must not host launches. Even an admitted chain keeps residual sequencer, ordering, and tooling risk. On Robinhood Chain, official docs describe sequencer-level screening that can exclude a transaction (for example one associated with a sanctioned address) before it is included; that is chain-level policy, not a protocol pause, and it can still stop a particular buy from landing.
* **Solana / SVM risk (added 2026-12-03, Revised 2026-12-03):** the Solana implementation is a separate program set, not a port of the EVM bytecode. Token-2022 hooks, PDA compute limits, and revoked upgrade authority on our programs are additional failure modes. Because v1 supply is independent, liquidity and the whale wall do not add up across chains. A later LotBridge, if added, could break lock and whale-wall invariants if it missed a lot timestamp or minted incorrectly. SVM parity with the EVM design is not assumed until it is proven in the §8.0 review. The Solana W2 mint-and-dilute design is **OPEN**.
* **Venue upgrade risk (added 2026-12-03):** if a Solana launch uses Orca, Raydium, or another third-party AMM, that venue's program may remain upgradeable. An upgrade could change pool behavior under sealed LP. Our adapter and token programs still have upgrade authority revoked; this residual cannot be removed without using only our own immutable AMM (§8.0, §4.9).
* **Badge or registry dependence (added 2026-12-03):** Orca requires a TokenBadge for a live TransferHook, and Raydium requires admin mint registration. Either party can refuse or delay listing. The TransferHook is never dropped to get listed.
* **Jupiter and Phantom routing risk (added 2026-12-03):** Phantom's built-in swap typically routes through Jupiter (and possibly other aggregators). Many hooked tokens receive no Jupiter route (TOKEN_NOT_TRADABLE). A preferred-venue launch is used only after a live mainnet Jupiter quote succeeds. If there is no route, the first-party dashboard swap remains available; that fallback has weaker discovery (§8.0).
* **Hook transaction-size risk (added 2026-12-03):** TransferHook remaining accounts can exceed Solana transaction size limits and cause swaps or sends to fail. A venue is used only if hook accounts fit. Buyers can still use the first-party path.
* **Name and ticker squatting (added 2026-12-03):** the sibling registry and same-address EVM rule distinguish official deployments from unofficial copies, but they cannot fully prevent someone from deploying a token that uses the same name or ticker. Buyers must still check the registry or the verification page (§8.7).
* **Sibling registry dependency (added 2026-12-03):** registry correctness depends on factory correctness. A factory bug could record a wrong sibling or fail to record a real one. Entries cannot be edited after they are written, which limits repair if a bug is found.
* **Phishing and fake front-ends:** fake sites or malicious approvals are outside contract control.
* **Autonomous treasury rigidity (T4):** no escape hatch beyond the circuit breaker; deliberate, flagged as a risk.
* **FDC dependency (§5.4):** if the keyless FDC has a bug, collected fees could be unreachable (principal unaffected).
* **Genesis platform token risk (added 2026-12-25):** if launched, the Genesis SafeSuperToken carries the same market, liquidity, and smart-contract risks as any other launch. Its market price can fall to zero, and governance participation does not guarantee platform adoption, fee volume, or token value (§7.6).
* Early-stage / OPEN parameters (§10) may change before lock.

### 9.3 User-facing language rule

All user-facing docs, dashboards, and marketing **must** use §9.1 / §9.2 language. **Do not** market SafeSuperToken launches as risk-free, rug-proof, guaranteed profit, or immune to loss. Use "rug-resistant."

## 10. Open Flags Summary (Architect Index)

*Revised 2026-11-20 and 2026-12-03. Resolved and removed: multisig threshold (no multisig), autoSwap toggle (fixed false), trusted-transfer identity model (dropped), whale-wall basis (total supply), exemption model (immutable constructor list), forfeit destination (T1), whale-wall scope for the first architecture pass (per chain, because v1 has no bridging; a later unified supply would reopen this), Solana supply for the first architecture pass (independent mint, no bridging).*

| Area | Open items |
| :---- | :---- |
| Bonding curve | **Resolved in v1.1 (2026-12-27):** constant-product curve with 50% curve sale (500M), 25% sealed LP (250M), 25% atomic graduation burn (250M), `R = V` zero-discontinuity presets (Micro 6/6 ETH, Standard 12/12 ETH, Deep 24/24 ETH). Still open: Solana curve parameter parity |
| Opening phase | **Resolved in v1.1 (2026-12-27):** lasts until 25% of curve sale (125M tokens) is sold (one-way latch); 50 bps wallet cap, 25 bps tx cap, 1 buy/wallet/block, 50 bps Base and 15 bps Robinhood per-block cap. Still open: Solana per-slot review (§8.0) |
| Price-impact cap | **Resolved (v1/v1.1):** 300 bps (3%) per trade from curve or pool reserves |
| Lot records | **Resolved on EVM (v1/v1.1):** 32 daily buckets per wallet, 12 monthly Boost cohorts, oldest-first bounded sell consumption, per-bucket effective lockupDuration packed in one slot. Still open: Solana PDA storage bounds |
| Minimum trade size | **Resolved on EVM (v1/v1.1):** 0.0001 ETH dust floor |
| Whale wall | **Revised 2026-12-27 (v1.1):** single-chain 1B launch scope (fallback 500M/chain if dual-chain without bridge); 1% per-wallet permanent wall. **Active residual risk:** Sybil / multi-wallet bundling (W4), mitigated in v1.1 by curve-sold opening phase, velocity lockup, 50% curve share, and token-page bundling warnings, but not eliminated. Still open: W2 per-event/per-period mint caps; Solana W2 design |
| Lockup | **Resolved in v1.1 (2026-12-27):** 3 to 14 day base lockup (default 7 days), velocity-scaled up to 14 days over a 15-minute linearly decaying 25M-token buy volume window; linear unlock ramp in `[L/2, L]` shortened by TWAB tenure; no relock. Still open: dilution-lot timestamp (L7) |
| Burn F2 | Scaling formula; rolling window length; **burn maximum** |
| Autonomous treasury | Exact pre-coded action set (T3); **T1 floor**; circuit-breaker absolute volume floor |
| Fee rail | V2 token-denominated fee handling; V4 hook design; buy/sell detection with routers and PoolManager; Solana token-side fee-swap details (WSOL collect and unwrap is decided, §3.1, §8.0) |
| Protocol-owned liquidity | ETH-to-LP conversion; TWAP band; gas multiple; Solana sealed-LP add path |
| LP Adapter | Dead-address convention; pause omit vs self-expire; registry; one vs many positions; V4 hooks |
| Fee claims | V4 hook-safe collect; collect args; FDC gas multiple |
| Creator Fee Window | Monthly % table; t0 share; start trigger; F1 time-box vs perpetual |
| Birthday Boost | **Holder Boost fee slice** and payout asset; commit-reveal timing; engagement metrics; vesting durations; attestation architecture / anti-gaming / privacy |
| Governance | Quadratic vs snapshot; quorum; vote duration; supermajority level; timelock durations |
| SaaS marketing | Exploratory only: architecture, gaming, pricing, privacy |
| Genesis platform token | **Live in v1; v1.1 migration ready (2026-12-28, §7.6):** `$SAFEST` (`TheSafest`) launched on Base (`8453`) & Robinhood Chain (`4663`) at `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` (Standard V4 curve, 7d lockup, 1%/1% ETH creator fees to 2-of-3 Safe, ratified in `docs/GENESIS_TOKEN_CHARTER.md`). v1.1 adds permissionless 1:1 `BurnToClaimMigration` on Base backed by the 25% graduation burn reserve (`250M` max), unlocked on claim, zero admin/snapshot/deadline |
| Chain eligibility | Admission reviews for Base (block-time and ordering), Robinhood Chain (block-time and ordering to be completed around the facts already recorded in §2.5 and §8.0), and Solana (full SVM profile in §8.0). **Revised 2026-12-03:** v1 has no bridging, so a timestamp-carrying Base-Robinhood path is not required for admission. |
| Solana supply | **Revised 2026-12-03: resolved for the first architecture pass:** the Solana mint is an **independent supply with no bridging**. Each chain has its own mint, liquidity, treasury, and fee program. |
| Solana bonding curve | **Revised 2026-12-03: resolved as a first-party curve:** Solana uses our own immutable bonding curve with virtual reserves and atomic graduation, at parity with §2.6. Not Meteora DBC and not Raydium LaunchLab. Still open, as on EVM: curve shape, virtual reserve size, graduation threshold. |
| Solana venues and fees | **Revised 2026-12-03:** our own Solana LP adapter is required (§4.9). Preferred public venue is Orca Whirlpools V2 with WSOL, used only after a TokenBadge, a live mainnet Jupiter quote, and hook accounts that fit. Raydium CPMM or full-range CLMM is the backup after mint registration and a Jupiter route; never Burn & Earn as the holder. Fallback is our own immutable AMM plus a dashboard swap. The public venue remains **OPEN until a badge or registry and a live Jupiter quote exist**. WSOL collect and unwrap is decided; token-side fee-swap details remain OPEN. |
| Solana W2 | **OPEN (Revised 2026-12-03):** SVM design for the W2 mint-and-dilute backstop. A TransferHook typically cannot change the transfer amount, so a straightforward port of EVM W2 may not work. |
| Future LotBridge | **Deferred (Revised 2026-12-03).** Revisit only after the core contracts are audited and live. If built, it must be an immutable, keyless, rate-limited factory component that uses only a native verification layer that actually exists for the route, carries lot timestamps (L5), and never uses a TheSafe.st validator set (§8.4). Historical bridge-hack losses are the reason this is deferred and why a custom validator set is rejected. |
| Unified supply | **Not in v1 (Revised 2026-12-03).** A later move to unified supply would **reopen** the per-chain whale wall decision. |
| Dashboard on-ramp | Optional later Relay funding and buy on-ramp (§8.6): no mint rights, no allowlist, never the only buy path. Not a v1 architecture blocker. |
| Sibling Solana link | **OPEN (Revised 2026-12-03):** exact verification mechanism for linking a Solana mint to an EVM launch (§8.7). Preferred option B is an EIP-712-style message from the original EVM deployer, verified on Solana with the secp256k1 recover syscall, submittable by anyone. Fallback option A is a one-time Solana wallet signature for the reverse link. Both require replay protection and cross-chain domain separation. One original EVM deployer wallet covers Base and Robinhood Chain. |
| Verification API | **Live on EVM (2026-12-28, §8.7):** zero-DB `Multicall3` verifier live at `https://thesafe.st/verify` and `https://api.thesafe.st/api/v1/verify/*` (OpenAPI 3.1.0) supporting multi-version v1 and v1.1 registries. Still open: Solana verifier parity and third-party scanner adoption |

## Next step

Docs reviewed and revised 2026-11-20 and 2026-12-03. **Next step is contract architecture**, freezing the remaining OPEN flags during implementation. The whale-wall scope and Solana-supply blockers are **resolved** (per-chain wall; separate supply; no bridging in v1). EVM venues are V4 primary and V2 fallback, with no V3. Solana uses our own curve and LP adapter; the public venue stays OPEN until a TokenBadge or mint registry and a live Jupiter quote exist. The Solana W2 design, the exact Solana link mechanism, and the verification API hosting model remain OPEN. The dashboard, including any optional Relay on-ramp, remains a separate, later build.

## 11. Document Control

| Field | Value |
| :---- | :---- |
| Title | TheSafe.st: SafeSuperToken Whitepaper (safest-product) |
| Path | docs/WHITEPAPER.md |
| Principle | Safest option always; never claim risk-free; buys never closed |
| Merged from | product-spec.md, lp-adapter-spec.md, treasury-disbursement-spec.md (+ brief §5 context) |
| Do not delete | brief.md (historical) |
| Status | Live EVM v1 Open Beta & v1.1 implementation specification (Solana SVM design remains pre-implementation) |

### Change log

| Date | Change |
| :---- | :---- |
| 2026-12-28 | Recorded live v1 `$SAFEST` Genesis deployment (`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` on Base `8453` and Robinhood Chain `4663`) and v1.1 permissionless 1:1 `BurnToClaimMigration` vault (`250M` max reserve from the graduation burn slice, unlocked on claim, zero admin/snapshot/deadline, pre-launch cutoff cap) in §7.6 and §10; documented shipped dashboard/API safety surfaces in §8.6 (bundling warnings, sell-panel unlock tracker, opt-in link-free XMTP unlock alerts, one-screen instant launch, automated 256x256 PNG logo pipeline, `tokenlist.json`, and copyable Submission Kit); updated §8.7 and §10 with the live zero-DB multi-version v1/v1.1 `Multicall3` verification API and `/verify` portal. |
| 2026-12-27 | v1.1 protocol upgrade specification and W4 Sybil update: reduced bonding-curve sale share from 5/6 to 1/2 (500M curve sale, 250M sealed LP, 250M atomic graduation burn) with exact zero-discontinuity `R = V` presets (Micro 6/6 ETH, Standard 12/12 ETH, Deep 24/24 ETH); replaced fixed 15-minute opening timer with a one-way 25% curve-sold threshold (125M tokens) keeping 0.5% wallet, 0.25% tx, one buy per wallet per block, and chain per-block caps; added velocity-scaled per-lot lockup within `[lockupPeriod, 14 days]` over a rolling 15-minute linearly decaying 25M-token buy volume window; scoped v1.1 launches to single-chain only (1B on one chain until an audited bridge exists; fallback 500M per chain); deployed on a new v1.1 factory leaving v1 tokens untouched; updated W4 Sybil risk in §2.2, §9.2, and §10 as an active residual risk mitigated but not eliminated. |
| 2026-12-25 | Added §7.6 Genesis Platform Community Token: commits to launching any platform community and growth-governance token as the canonical Genesis SafeSuperToken on Base under identical safety invariants (no separate looser-rule financing token, zero team pre-mint, ETH-only creator fee inflows), defines the strict boundary keeping all deployed token contracts immutable and non-governable, adds §9.2 risk disclosure, and tracks remaining Genesis launch parameters in §10. |
| 2026-11-14 | Merged three specs into this whitepaper. |
| 2026-12-03 | Multi-chain and safety edits (backup: archive/2026-12-03/). Applied blikmaniac's suggestion (comment on §1.5, 2026-11-20) that the product is better treated as chain-agnostic, scoped by Lane to target launch chains **Base**, **Robinhood Chain**, and **Solana**. Retitled §1.5; rewrote the §1 intro; added the §8.0 EVM and Solana eligibility checklists; limited the same-address rule to EVM chains; added chain and Solana residual risks in §9.2; flagged whale-wall scope, Solana supply, and Solana bonding-curve parity in §10, with whale-wall scope as a blocker before contract architecture. Set the recommended lock default to **7 days**, keeping the 3-to-14-day range and 3-day floor (L1, §2.1). Added the deposit-only addLiquidity path in §4.5 and §4.7 so protocol-owned liquidity can grow without adapter reinvesting (§3.4). |
| 2026-12-03 | Separate-supply and on-ramp revision (backup: archive/2026-12-03/safesupertoken-whitepaper.pre-bridge.md). Adopted **separate supply per chain** for v1 and the first architecture pass, with **no bridging**; each chain has its own mint, liquidity, treasury, and FDC. Resolved the whale-wall blocker as **per chain**. Recorded a later, optional Relay dashboard on-ramp (fresh home-chain lot; no mint rights; never the only buy path) and its §9.2 residual risks (solver, refund, screening, Security Council). Deferred a first-party LotBridge until after core contracts are audited and live, with the rule that it must be immutable, keyless, rate-limited, a factory component, and limited to a native verification layer that exists for the route; never a TheSafe.st validator set. Noted that a later unified supply would reopen the per-chain whale wall decision. |
| 2026-12-03 | Sibling registry and per-chain wall rationale (backup: archive/2026-12-03/safesupertoken-whitepaper.pre-registry.md). Added the safety rationale for a per-chain whale wall versus a cross-chain wall (§2.2, §8.4). Added §8.7 SiblingRegistry: same CREATE2 address on EVM chains; factory-only, append-only, no-admin registry; one original EVM deployer wallet covers Base and Robinhood Chain; Solana link preferred option B (EIP-712-style message, secp256k1 recover, anyone may submit) with fallback option A (one-time Solana wallet signature), exact mechanism OPEN. Dashboard verified-sibling badge and honest per-chain stats (§8.6). Public read-only verification page and API as an integration goal, must read only from on-chain state. Added §9.2 risks for name and ticker squatting and registry dependence on the factory. |
| 2026-12-03 | EVM venue and Solana LP plan (backup: archive/2026-12-03/safesupertoken-whitepaper.pre-solana-lp.md). Set Uniswap V4 as the primary EVM venue, Uniswap V2 with burned LP as the simple fallback, and **no V3** (no hooks, extra audit path; both target chains have V4). For Solana: our own immutable bonding curve (not Meteora DBC, not Raydium LaunchLab); our own keyless Solana LP adapter with upgrade authority revoked (§4.9); Orca Whirlpools V2 with WSOL as the preferred public venue only after a TokenBadge, a live Jupiter quote, and hook accounts that fit; Raydium CPMM or full-range CLMM as backup after mint registration and a Jupiter route (never Burn & Earn as the holder); own immutable AMM plus dashboard swap as fallback. TransferHook is never dropped to get listed. No PermanentDelegate and no freeze authority. Fee path is WSOL collect and unwrap, with later slippage-limited swaps for token-side fees. Solana W2 remains OPEN. Added §9.2 residual risks for venue upgrades, badge or registry dependence, Jupiter and Phantom routing, and hook transaction size. |
| 2026-11-20 | Review revision (backup: archive/2026-11-20/). Applied the 18 approved recommendations: one lock clock (L1, cooldown 1); no relock (L3); timestamp carried on transfers and bridging, trusted transfer dropped (L5, L6); whale wall on total supply with immutable exemptions (W1); keyless Fee Disbursement Contract, no multisig (§5, §6); Boost redirect only in 48h windows with T1 floor (B7, T1); single LP fee flow, adapter never reinvests (§3.4, §6.1); supply growth only via capped W2, holder Boost pre-funded (B15); language fixes and burn maximum (F2); bridge and owner limits, non-upgradeable token (G5, §8.4, §8.5); bounded lot records (§2.4); single forfeit destination (§3.3); no swaps in transfers, fees in ETH, autoSwap fixed false (§3.1); circuit breaker hardening (T2); bonding curve (§2.6); opening-phase caps and price-impact cap (§2.5); protocol-owned liquidity (§3.4). Also applied audit fixes: "unvested" defined (§2.1), auto-compound wording removed (§8.1), reward-per-share accumulator, 1e18 rounding, minimum trade size, reentrancy and CEI, protocol-address transfer rejection, same address on every chain, required slippage limit, gas-aware claims, post-graduation TWAP buybacks. Added §1.2 to §1.4 (guiding goal, buys-never-closed rule, $1 launch vision) and the expanded §9.2 residual risks. Removed em and en dashes. |

*End of whitepaper.*
