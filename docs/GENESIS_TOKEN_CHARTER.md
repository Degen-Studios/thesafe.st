# TheSafe.st Genesis Platform Community Token Charter

> **Status:** **LIVE ON BASE MAINNET (`8453`) & ROBINHOOD CHAIN (`4663`)** (`2026-12-26`). Genesis SafeSuperToken (`TheSafest` / `$SAFEST`) is deployed at identical CREATE2 address [`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`](https://basescan.org/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code) on **Base Mainnet (`8453`, block `75717204`, tx [`0x017697e6...56f43ac`](https://basescan.org/tx/0x017697e680e5cddf15411156f30e644cb485af118d2f8df2c3d11bf3656f43ac), canonical governance anchor)** and as an official sibling on **Robinhood Chain (`4663`, block `147402688`, tx [`0xdfbc38be...cd6040a5`](https://robinhoodchain.blockscout.com/tx/0xdfbc38be37923a39219d8afa052486c68b900c78a4c4e47e450dcdbccd6040a5))** with creator inflows bound to the deterministic 2-of-3 Safe v1.4.1 `PLATFORM_TREASURY` (`0xB789835b1346554b9704BB82a1AeB013FA67AAE7`). Live as **v1 Open Beta** (self-audited, Slither + `forge lint` + 5,000-run fuzz / 512x100 stateful invariants clean; independent external audit pending and designated Priority #1 for early Safe inflows). Implements [WHITEPAPER.md](WHITEPAPER.md) §7.6 and [MAINNET_RUNBOOK.md](MAINNET_RUNBOOK.md) Section 1 & Section 7.
> **Compliance Disclosure:** The Genesis SafeSuperToken is **rug-resistant** by verifiable on-chain design and is **never risk-free**. It is designed strictly for community governance, ecosystem growth, and platform utility, never as a risk-free asset or a passive profit-sharing or dividend instrument.

---

## Article I: "Eat Your Own Cooking" Protocol Invariants

TheSafe.st will not issue a separate, looser-rule team financing or utility token with pre-minted allocations, weakened lockups, or bypassed whale walls. The platform's native community and governance token launches as **Token #1 (Genesis SafeSuperToken)** on **Base Mainnet (`8453`)** (v1 Open Beta; external audit pending) directly through the canonical, zero-admin `TokenFactory` under the exact same immutable safety invariants as every third-party launch:

1. **Zero Pre-Mint & Fixed 1B Supply:** `1,000,000,000` tokens minted once into the immutable `BondingCurve` with zero team allocation and zero mint authority.
2. **Per-Chain W1 Whale Wall & Opening Caps:** Permanent `1.00%` wallet cap, `0.50%` opening wallet cap, `0.25%` opening tx cap, `50 bps` per-block Base opening cap, and `3.00%` max single-trade spot price impact.
3. **Hard Lot Lockup & Continuous Ramp:** Recommended **7-day** launcher hard lockup (within the immutable 3 to 14 day bounds), oldest-first bounded 32-bucket FIFO lot accounting, and permanent sellability after unlock (zero closing sale windows or relocks).
4. **Sealed Uniswap V4 Liquidity:** Atomic graduation from `BondingCurve` into a full-range Uniswap V4 position NFT permanently custodied by the keyless `UniswapV4Adapter` (zero withdrawal, transfer, or reposition functions).
5. **ETH-Only Creator & Ecosystem Inflows:** Creator fees (`0` to `2%`, paid strictly in ETH) and the 6-month declining Creator Fee Window flow to the `creatorPayoutAddress` (the deterministic `PLATFORM_TREASURY` Safe multisig). The team never accumulates or dumps fee tokens.
6. **Live Accountability:** On-chain quarterly `BoostVault.postUpdate(bytes32)` updates and `CTOGovernor` 14-day TWAB accountability apply identically to the Genesis token.

---

## Article II: Strictly Bounded Governance Scope

Long-term Genesis token holders (weighted by **14-day TWAB** with a **14-day minimum continuous holding age**, matching §7.4 `G3`) govern **additive platform-level surfaces only**:

| Surface | Allowed Governance Actions | Funding / Execution Boundary |
| --- | --- | --- |
| **Ecosystem Growth & Grants** | Allocate ecosystem ETH budgets to independent security audits (Priority #1 for early Safe inflows), bug bounties, creator grants, community growth campaigns, and scanner/wallet integrations. | Drawn exclusively from Genesis creator/ecosystem ETH inflows held in the public Safe multisig; **never** from any user token's T1 treasury, FDC, or LP. |
| **Chain Admission & Roadmap Prioritization** | Signal priority order for candidate chain `§8.0` eligibility reviews (e.g., Robinhood Chain expansion, Solana SVM milestones, future EVM L2s) and opt-in future factory versions (such as a deferred `LotBridge`, §8.4). | New chain admission still requires a passing technical `§8.0` eligibility review; existing deployed factories remain immutable. |
| **Creator SaaS Utility & Holder Perks** | Prioritize `§7.5` social attestation and marketing dashboard features; define TWAB-gated access tiers, attestation credits, or creator dashboard perks. | Off-chain SaaS utility only; never alters on-chain token fees or trading rules. |
| **Genesis Creator Payout & Accountability** | Exercise standard `CTOGovernor` 14-day TWAB governance on the Genesis suite's `currentOwner` and timelocked (48h) `creatorPayoutAddress`. | Identical to every other SafeSuperToken launch. |

---

## Article III: Permanently Non-Governable Invariants

No vote, quorum, supermajority, or multisig action by Genesis holders or the core team can ever modify, pause, or touch:

- Any deployed third-party (or Genesis) `SafeSuperToken` contract, supply cap, whale wall, lockup schedule, or transfer rule.
- Any `BondingCurve`, `UniswapV4Adapter`, `UniswapV2Adapter`, `SafeSuperHook`, `FeeDisbursementContract`, `AutonomousTreasury` (T1/T2/T3), or `BoostVault`.
- The **buys-never-closed** invariant (§1.3).
- Locked fee rates (`0.20%` Platform, `0.30%` POL, `0.10%` Holder Boost, `0.30%` Burn, `0` to `2%` Creator ETH fee).
- Any entry already written to the append-only `SiblingRegistry`.

Every token launched on TheSafe.st remains 100% sovereign and immutable regardless of platform governance outcomes.

---

## Article IV: Canonical v1 Chain Anchor

Because v1 enforces separate per-chain supply with no bridging (§8.4), Genesis platform governance is anchored canonically on **Base Mainnet (`8453`)** so voting never depends on cross-chain bridges, relayers, or oracles. The official identical-address sibling on **Robinhood Chain (`4663`)** (`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`, recorded transparently in `SiblingRegistry`, §8.7) and any future Solana sibling report independent per-chain supply, curves, and stats and do not combine voting power across unbridged chains.

---

## Article V: Proposal & TWAB Voting Process (Platform Growth)

1. **Eligibility:** Proposal submission and voting require at least **14 days** of continuous holding age (`SafeSuperToken.minAgeMet(voter, snapshotTs)`), weighted by trailing **14-day TWAB** (`twabAt(voter, snapshotTs - 14 days, snapshotTs)`).
2. **Thresholds (aligned with `CTOGovernor`):**
   - Proposal submission threshold: `0.50%` of circulating supply TWAB (`50 bps`).
   - Discussion window: minimum `72 hours` public review before snapshot.
   - Voting window: `7 days` (`604,800` seconds).
   - Quorum: `10.00%` of circulating supply TWAB (`1,000 bps`), simple majority `forVotes > againstVotes`.
3. **Execution Transparency:** Passed ecosystem-grant proposals are executed by the public `PLATFORM_TREASURY` Safe multisig within `7 days` of vote close, with transaction hashes logged alongside quarterly `BoostVault.postUpdate(bytes32)` commitments.

---

## Article VI: Live Mainnet Launch Record & Ratified Parameters

All launch parameters below are ratified and deployed live on **Base Mainnet (`8453`)** and **Robinhood Chain (`4663`)** for **v1 Open Beta** (self-audited, static analysis & deep invariant fuzzing clean; independent external audit pending as Priority #1 for Safe inflows):

| Parameter | Recommended Default | Deployed Mainnet Value (`8453` == `4663`) |
| --- | --- | --- |
| **Networks** | Base Mainnet (`8453`, governance anchor) + Robinhood Chain (`4663`, sibling) | **Base (`8453`, block `75717204`) & Robinhood Chain (`4663`, block `147402688`)** |
| **Genesis Token (`SafeSuperToken`)** | Deployed via canonical `TokenFactory` (`0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1`) | **`0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`** ([BaseScan](https://basescan.org/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code)) |
| **Launch Transactions** | Pure fair launch via `TokenFactory.launchToken` | Base: [`0x017697e6...56f43ac`](https://basescan.org/tx/0x017697e680e5cddf15411156f30e644cb485af118d2f8df2c3d11bf3656f43ac); Robinhood: [`0xdfbc38be...cd6040a5`](https://robinhoodchain.blockscout.com/tx/0xdfbc38be37923a39219d8afa052486c68b900c78a4c4e47e450dcdbccd6040a5) |
| **Launch ID** | Deterministic `keccak256(deployer, nonce, name, symbol)` | `0xac7ec124985f65fe915e7566d1eb07f3bbbb508c5827b19f5e0039380c2c3ce6` (Identical across `8453` & `4663`) |
| **Token Name** | `TheSafest` | **`TheSafest`** (Live) |
| **Token Symbol** | `$SAFEST` | **`$SAFEST`** (Live) |
| **Graduation Venue** | Uniswap V4 (`0`, primary) | **Uniswap V4** (Live on both chains) |
| **Curve Preset** | `Standard` (`3 ETH` virtual / `12 ETH` target) | **`Standard` (`3 ETH` virtual / `12 ETH` target)** (Live on both chains) |
| **Hard Lockup (`L1`)** | `7 days` (`604,800` seconds) | **`7 days` (`604,800` seconds)** (Live on both chains) |
| **Buy / Sell Creator Fee (`F1`)** | `100 bps` (`1.00%` ETH) / `100 bps` (`1.00%` ETH) | **`100 bps` (`1.00%` ETH) / `100 bps` (`1.00%` ETH)** (Live on both chains) |
| **Creator Payout Address** | Deterministic `PLATFORM_TREASURY` Safe v1.4.1 (2-of-3, `saltNonce = 8453466301`) | **`0xB789835b1346554b9704BB82a1AeB013FA67AAE7`** (Verified identical across Base `8453` & Robinhood `4663`) |
| **Initial Atomic Launch Buy** | Optional small buy (`<= 0.25%` opening tx cap) disclosed publicly | **`0 ETH` (Pure fair launch; zero initial team buy)** (Verified on-chain on both chains) |
| **External Audit Status** | Independent third-party review on `v1.0.0-rc1` (`7b2cb80`) | **v1 Open Beta (External Audit Pending; Priority #1 for Safe ETH inflows; open review live at `/audit`)** |

### Live 7-Contract Genesis Suite (Identical Addresses on Base `8453` & Robinhood Chain `4663`)

- `SafeSuperToken ($SAFEST)`: `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` ([BaseScan](https://basescan.org/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D#code))
- `BondingCurve`: `0x17fBBF87B6025f002e45c524704878Fb84863ee6` ([BaseScan](https://basescan.org/address/0x17fBBF87B6025f002e45c524704878Fb84863ee6#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0x17fBBF87B6025f002e45c524704878Fb84863ee6#code))
- `UniswapV4Adapter`: `0x50b20A8a64ae744E0a163044B4ECC064DD3d3A72` ([BaseScan](https://basescan.org/address/0x50b20A8a64ae744E0a163044B4ECC064DD3d3A72#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0x50b20A8a64ae744E0a163044B4ECC064DD3d3A72#code))
- `FeeDisbursementContract`: `0x7Bc7A3240109ad4e71773A3A06Ba37e8C364de56` ([BaseScan](https://basescan.org/address/0x7Bc7A3240109ad4e71773A3A06Ba37e8C364de56#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0x7Bc7A3240109ad4e71773A3A06Ba37e8C364de56#code))
- `AutonomousTreasury`: `0x17A31a2222E586b8783E433C076742DaB12AA7a0` ([BaseScan](https://basescan.org/address/0x17A31a2222E586b8783E433C076742DaB12AA7a0#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0x17A31a2222E586b8783E433C076742DaB12AA7a0#code))
- `BoostVault`: `0xe37d422f2047f510B8BeDaC45F9133026F4AC462` ([BaseScan](https://basescan.org/address/0xe37d422f2047f510B8BeDaC45F9133026F4AC462#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0xe37d422f2047f510B8BeDaC45F9133026F4AC462#code))
- `CTOGovernor`: `0x7670Eb994AF7D797B09dC5E0B4cC8CbbE54f0cf8` ([BaseScan](https://basescan.org/address/0x7670Eb994AF7D797B09dC5E0B4cC8CbbE54f0cf8#code) / [Blockscout](https://robinhoodchain.blockscout.com/address/0x7670Eb994AF7D797B09dC5E0B4cC8CbbE54f0cf8#code))

### v1.1 Base Upgrade & Permissionless 1:1 Burn-to-Claim Migration Addendum (2026-12-28)

To bring `$SAFEST` onto the upgraded v1.1 curve economics (50% curve sale / 25% sealed Uniswap V4 LP / 25% graduation burn reserve, 25% curve-sold opening-cap latch, velocity-scaled 3 to 14 day lockups, and single-chain focus on Base `8453`) without touching the immutable v1 contracts, the v1.1 `$SAFEST` relaunch pairs with an immutable, zero-admin `BurnToClaimMigration` vault on Base (`8453`):

- **Permissionless 1:1 exchange:** Any Base v1 `$SAFEST` holder can burn v1 `$SAFEST` and receive v1.1 `$SAFEST` 1:1 on-chain via `/migrate` (or direct contract calls), with zero admin keys, zero off-chain snapshots, and zero expiration deadline.
- **Unlocked on claim & bounded reserve:** Claimed v1.1 tokens are immediately sellable with no fresh lockup attached. The migration vault is funded strictly from the 25% graduation burn reserve (`250,000,000` tokens max), leaving the 50% bonding curve (`500M`) and 25% permanently sealed LP (`250M`) untouched, and enforces an on-chain pre-launch cutoff cap to block post-launch arbitrage.
- **Existing v1 markets untouched:** v1 `$SAFEST` on Base (`8453`) and its sibling on Robinhood Chain (`4663`) are immutable and keep trading normally. See [SAFEST_V1_1_MIGRATION_ANNOUNCEMENT.md](SAFEST_V1_1_MIGRATION_ANNOUNCEMENT.md) and Section 8 of [MAINNET_RUNBOOK.md](MAINNET_RUNBOOK.md).

---

## Article VII: Compliance & Risk Disclosure

- **Not Risk-Free:** Market price can fall to zero; liquidity can become thin; smart-contract and L2 sequencer risks remain even after independent audit.
- **No Passive Profit Promise:** Holding the Genesis token does not grant ownership equity, revenue dividends, or guaranteed returns. Platform fees sustain infrastructure, sealed liquidity, and autonomous token mechanics as coded on-chain.
- **Public Verification:** The live Genesis `$SAFEST` siblings on Base (`8453`) and Robinhood Chain (`4663`) are verifiable strictly from on-chain RPC state at [https://thesafe.st/verify?chain=all&address=0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D](https://thesafe.st/verify?chain=all&address=0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D), `GET https://api.thesafe.st/api/v1/verify/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`, and on the live dashboards for [Base (`8453`)](https://thesafe.st/token/8453/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D) and [Robinhood Chain (`4663`)](https://thesafe.st/token/4663/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D).
