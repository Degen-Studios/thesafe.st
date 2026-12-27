# TheSafe.st Open Security Review & Audit Outreach Kit (`v1.0.0-rc1`)

> **Usage Note (For Humans & Outreach Agents):** This file contains ready-to-send outreach templates for inviting independent Solidity security researchers, audit firms, and ecosystem grant programs to review the frozen `SafeSuperToken v1` (`v1.0.0-rc1`) smart contract suite.
> **Compliance Rule:** Always describe tokens launched on TheSafe.st as **rug-resistant** by verifiable on-chain design, never risk-free. Never claim that a third-party commercial audit has been completed until an independent report is published on `https://thesafe.st/audit`.

---

## Verified Reference Metadata

| Field | Value |
| --- | --- |
| **Project** | TheSafe.st (`SafeSuperToken v1`, Open Beta) |
| **Release Status** | v1 Open Beta, internal testing only (Foundry tests, invariant fuzzing, and Slither static review). No external audit yet; seeking an independent external security review |
| **Freeze Tag & Commit** | `v1.0.0-rc1` (annotated tag on commit `7b2cb80`; zero contract drift) |
| **Target Networks** | Base Mainnet (`8453`, V4 primary + V2 fallback) and Robinhood Chain (`4663`, V4): **Live Open Beta** with identical CREATE2 singletons (`TokenFactory` `0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1`, `SiblingRegistry` `0x936EF18c1B983689503d39d009CBD50F2b040c8a`, `SafeSuperHook` `0x1c4eCED9f651b6EDe96553FdD08685e71d6E30CC`) |
| **Genesis Token #1 (`$SAFEST`)** | Base Mainnet (`8453`) & Robinhood Chain (`4663`): `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D` (identical deterministic 7-contract sibling suite across both chains; all 7 child contracts verified on BaseScan/Sourcify & Robinhood Blockscout/Sourcify; live at https://thesafe.st/token/8453/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D and https://thesafe.st/token/4663/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D) |
| **Contract Scope** | 16 concrete Solidity `0.8.26` contracts, 7 libraries, 11 interfaces (all under EIP-170 cap) |
| **Automated Verification** | 49 Foundry tests (5,000 fuzz runs), 8 stateful invariants (512 runs x 100 depth, 51,200 calls, 0 breaks), Slither & `forge lint` triaged with 0 confirmed exploitable findings. Internal testing only; no external audit yet |
| **Pre-Audit Remediations** | 5 security issues (`F-01` Critical through `F-05` Low) fixed and locked with regression tests before freeze |
| **Public Audit Portal** | https://thesafe.st/audit |
| **Public Review Archive** | https://thesafe.st/downloads/thesafest-audit-v1.0.0-rc1.tar.gz |
| **Archive SHA-256** | `defd6f3efa9cd450a48cbe22246835d011d1ce34687da2966d875a70e46d37bd` |
| **Source Repository** | https://gitlab.com/degen-studios/thesafe.st/safe.st |
| **Responsible Disclosure (private)** | GitLab confidential issues: open https://gitlab.com/degen-studios/thesafe.st/safe.st/-/issues/new and check "This issue is confidential" before submitting; or email flyingmongoose@degen-studio.com. Please do not report vulnerabilities in public issues. GitHub private vulnerability reporting may be added later. Metadata: https://thesafe.st/.well-known/security.txt |
| **Platform Treasury Safe** | `0xB789835b1346554b9704BB82a1AeB013FA67AAE7` (2-of-3 Safe v1.4.1 on Base `8453` & Robinhood `4663`). Deliberate and platform-only: it holds platform funds, is tied to the `$SAFEST` launch token, and has no power over any token. Tokens themselves have no admin keys, no proxy, and no multisig. Independent audit funding is Priority #1 per Genesis Charter Article II |

---

## Immutability, Admin Surface & the Platform Treasury

- **Token contracts:** Every launched token suite is made of immutable contracts with no admin keys, no proxy, no multisig, and no upgrade path. Nobody can mint supply, upgrade logic, pause buys, or withdraw sealed or burned LP.
- **Platform treasury Safe:** The 2-of-3 Safe v1.4.1 at `0xB789835b1346554b9704BB82a1AeB013FA67AAE7` is deliberate. It holds platform funds only, is tied to the `$SAFEST` launch token (which routes its creator fees to it), and has no power over any token. It is not a token-level control, so it does not contradict the no-admin, no-multisig design of the tokens.
- **Chosen once at launch, then fixed in the token:** the launcher picks the token name and symbol, the lockup period (3 to 14 days), the creator buy and sell fees (0 to 2% each, paid in ETH), the bonding curve preset (Micro 6 ETH, Standard 12 ETH, or Deep 24 ETH graduation target), the graduation venue (Uniswap V4, or Uniswap V2 on Base only), and the creator payout address. After launch these cannot be changed by anyone, except the creator payout address, which the token's CTO governance can move only behind a 48-hour timelock.
- **Audit status:** v1 Open Beta with internal testing only. There is no external audit yet. Tokens are rug-resistant by verifiable on-chain design, never risk-free.

---

## Template 1: Email Outreach (Independent Researchers & Audit Firms)

**Subject:** `Open Security Review Invitation: TheSafe.st v1.0.0-rc1 (Immutable Uniswap V4 Hook + Launchpad on Base and Robinhood Chain)`

```text
Hi [RECIPIENT_NAME],

We are launching TheSafe.st v1 in Open Beta on Base Mainnet (8453) and Robinhood Chain (4663) and are inviting independent Solidity security researchers and audit teams to review our frozen release candidate (v1.0.0-rc1).

What makes the codebase interesting to review:
- EVM token launchpad built from immutable contracts with no admin keys, no proxy, no multisig, and no upgrade path, designed to be rug-resistant by verifiable on-chain invariants (never risk-free). The separate platform treasury Safe (2-of-3) holds platform funds only and has no power over any token.
- Custom Uniswap V4 hook (SafeSuperHook) enforcing a permanent 1% per-wallet cap (W1), 3% max single-trade spot price impact, 32-bucket FIFO lot lockups with linear unlock ramps, sealed full-range V4 LP NFT custody (UniswapV4Adapter, zero withdrawal path), ETH-only creator fees, 30 bps trade burn, and a 14-day TWAB CTOGovernor.
- Clean, self-contained Foundry repository: 16 concrete contracts, 7 libraries, 49 unit, fuzz, and invariant tests (verified at 5,000 fuzz runs), plus separate live fork tests, and 8 stateful invariants (verified at 512 runs x 100 depth with 0 breaks). Slither and forge lint have been run and triaged with 0 confirmed exploitable findings, and 5 pre-audit issues (F-01 through F-05) are documented with regression tests. Zero contract changes since freeze tag v1.0.0-rc1 (commit 7b2cb80).

Everything needed to reproduce and review locally in minutes is public:
- Audit scope & reproduction guide: https://thesafe.st/audit
- Frozen v1.0.0-rc1 review archive: https://thesafe.st/downloads/thesafest-audit-v1.0.0-rc1.tar.gz
- Archive SHA-256: defd6f3efa9cd450a48cbe22246835d011d1ce34687da2966d875a70e46d37bd
- Source repository: https://gitlab.com/degen-studios/thesafe.st/safe.st
- Private disclosure: GitLab confidential issue (open https://gitlab.com/degen-studios/thesafe.st/safe.st/-/issues/new and check "This issue is confidential") or email flyingmongoose@degen-studio.com
- Security metadata (RFC 9116): https://thesafe.st/.well-known/security.txt

If you are an independent security researcher looking for a real Uniswap V4 hook and launchpad codebase for a public shadow-review portfolio piece, we would gladly publish and credit your report with links to your profile on https://thesafe.st/audit (and independent audit / bug-bounty grants are Priority #1 for our platform-only 2-of-3 treasury Safe at 0xB789835b1346554b9704BB82a1AeB013FA67AAE7 under the Genesis Charter).

If you represent an audit team or security grant program, we would also welcome a scope review, fee quote, or grant recommendation.

Thanks for taking a look!
[SENDER_NAME]
TheSafe.st
```

---

## Template 2: Short Community Post / DM (Discord, X, Telegram)

```text
Looking for independent Solidity security eyes on TheSafe.st v1.0.0-rc1 (Uniswap V4 hook + rug-resistant launchpad on Base & Robinhood Chain; immutable contracts with no admin keys or upgrade path; never risk-free). Unaudited beta: internal testing only, no external audit yet.

Scope: 16 contracts, 7 libs, 49 Foundry tests (5k fuzz runs), 8 stateful invariants (512x100, 0 breaks), Slither + forge lint triaged, frozen at tag v1.0.0-rc1 (commit 7b2cb80).

Everything is public and reproducible locally in 2 minutes:
- Scope & bundle: https://thesafe.st/audit
- Tarball SHA-256: defd6f3efa9cd450a48cbe22246835d011d1ce34687da2966d875a70e46d37bd
- Repo: https://gitlab.com/degen-studios/thesafe.st/safe.st
- Private disclosure: GitLab confidential issue (https://gitlab.com/degen-studios/thesafe.st/safe.st/-/issues/new, mark it confidential) or email flyingmongoose@degen-studio.com

Great portfolio target if you want to publish an independent shadow review of a production Uniswap V4 hook + FIFO lot lockup + TWAB governance suite (full attribution on https://thesafe.st/audit; independent audit grants are Priority #1 for the public treasury Safe).
```

---

## Template 3: Ecosystem / Audit Grant Application Summary (Base / Uniswap Foundation)

```text
Project: TheSafe.st (SafeSuperToken v1)
Category: Public-Good Security Infrastructure / Uniswap V4 Hook on Base Mainnet (8453)
Status: Frozen v1.0.0-rc1 (commit 7b2cb80), internal testing only, no external audit yet, source available, live in Open Beta

Summary:
TheSafe.st is an EVM token launchpad built from immutable contracts with no admin keys, no proxy, no multisig, and no upgrade path, built natively on Uniswap V4 hooks (SafeSuperHook) to eliminate common rug-pull vectors on Base (admin mints, proxy upgrades, LP pulls, opening-block sniper dumps, and token-fee dumping) while remaining 100% open-source and verifiable on-chain via a public zero-DB Multicall3 API (https://api.thesafe.st/api/v1/verify/openapi.json).

Grant Request Purpose:
Subsidizing an independent third-party smart contract security audit of our frozen 16-contract v1.0.0-rc1 Uniswap V4 hook and launchpad suite (scope, Foundry benchmarks, and SHA-256 review bundle published at https://thesafe.st/audit).
```

---

## Suggested Distribution Targets

1. **Independent Researcher Communities (Free Shadow Reviews / Portfolio Credit):**
   - Cyfrin Updraft & CodeHawks Discord (security review / open-source audit channels)
   - Secureum Discord / alumni channels
   - Cantina & Spearbit community channels
   - Uniswap V4 Hooks developer Discords & Atrium Academy alumni
2. **Ecosystem Audit Grants (Zero Upfront Cost):**
   - Base Builder Grants / Onchain Summer & Base ecosystem security grants
   - Uniswap Foundation Hook & Ecosystem Security Grants
3. **Commercial Audit Quote Requests (Budget Planning for Safe Priority #1):**
   - Request scope quotes from 2 to 3 boutique Uniswap V4 / Foundry audit shops (share `https://thesafe.st/audit`) so the exact ETH target for the `PLATFORM_TREASURY` Safe (`0xB789835b1346554b9704BB82a1AeB013FA67AAE7`) is publicly known.
