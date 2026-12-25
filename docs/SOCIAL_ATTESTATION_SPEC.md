# TheSafe.st Creator Social Attestation & Marketing Utility Spec (§7.5)

> **Status:** Exploratory post-mainnet architecture specification for [WHITEPAPER.md](WHITEPAPER.md) §7.3 (`B11` to `B14`) and §7.5. **Zero changes to `v1.0.0-rc1` smart contracts are required**: all cryptographic commitments integrate directly with the existing immutable `BoostVault.postUpdate(bytes32 updateHash)` entrypoint.
> **Trust-Model Disclosure:** Social engagement attestations are issued by an off-chain platform attester service. This is an **explicit trust assumption**, not a trustless on-chain oracle, and can never affect token trading, liquidity, T1 treasuries, or holder funds.

---

## 1. Objective & Design Boundary

`SafeSuperToken v1` already requires creators to post `3` spaced on-chain updates (`>= 7 days` apart) per 91-day quarter via `BoostVault.postUpdate(bytes32 updateHash)` to qualify for the quarterly Creator Boost (`+5` to `+18 bps` during 48h windows). Today, `updateHash` is an opaque 32-byte commitment chosen by the creator.

The §7.5 Marketing & Attestation Utility upgrades that surface into a creator-friendly control center that:
1. Turns quarterly qualification into a useful publishing workflow (draft, schedule, and cross-post project updates to X, Farcaster, Telegram, and `/token/...` feeds).
2. Produces **verifiable, publicly auditable cryptographic attestation envelopes** hashed into `BoostVault.postUpdate(bytes32 updateHash)`.
3. Surfaces a transparent **Credibility Score** and verifiable update timeline on `/token/{chainId}/{address}` to help communities evaluate active creators and `CTOGovernor` takeover candidates (§7.4 `G2`).
4. Preserves **zero-gate sovereign fallback**: any creator can always call `BoostVault.postUpdate(bytes32)` directly on-chain without using the SaaS tool.

---

## 2. Canonical `updateHash` Commitment Schema (v1 Compatible)

Because `BoostVault.postUpdate(bytes32)` is already frozen in `v1.0.0-rc1`, the SaaS utility anchors structured, verifiable off-chain proofs into that exact `bytes32` slot:

```text
AttestationEnvelope (JSON, stored on IPFS / Arweave / R2 + served via API):
{
  "version": "1",
  "chainId": 8453,
  "token": "0x...",
  "quarterIndex": 0,
  "sequence": 1,
  "publishedAtUnix": 1798236000,
  "title": "Q1 Liquidity & Integration Milestone",
  "bodySha256": "0x...",
  "channels": [
    {
      "platform": "x" | "farcaster" | "telegram" | "github",
      "handleCommitment": "0x...",      // keccak256(platform || handle || optionalSalt)
      "postId": "189234...",
      "postUrl": "https://...",         // omitted when privacy mode is enabled
      "verifiedAtUnix": 1798236060,
      "metricsSnapshot": {
        "uniqueReplies": 18,
        "uniqueReposts": 24,
        "accountAgeDays": 420
      }
    }
  ],
  "onChainActivitySnapshot": {
    "blockNumber": 76554956,
    "uniqueCounterparties30d": 142,
    "lpDepthEth": "14.20"
  },
  "attester": "0x<ATTESTER_SIGNER_PUBKEY>",
  "attesterSig": "0x<EIP712_OR_ED25519_SIG>"
}
```

The on-chain commitment passed to `BoostVault.postUpdate(updateHash)` is:

```solidity
updateHash = keccak256(
    abi.encode(
        keccak256("TheSafestCreatorUpdateV1"),
        chainId,
        token,
        quarterIndex,
        keccak256(canonicalJsonBytes)
    )
);
```

Anyone (dashboard, CTO voter, or independent verifier) can fetch the JSON envelope, recompute `updateHash`, confirm it matches the immutable `CreatorUpdatePosted(quarterIndex, updateHash)` event log on-chain, and verify `attesterSig`.

---

## 3. Answering the Four §7.5 Open Questions

### (a) Origin vs External Post Verification
- **Hybrid support (both paths):**
  1. **Direct scheduling/publishing (recommended):** Creator connects official project accounts via OAuth (X, Farcaster signer, Telegram bot admin) and publishes through the dashboard, which immediately captures the canonical post ID and signs the attestation.
  2. **External post verification (opt-in):** Creator posts natively on X/Farcaster/GitHub including a short deterministic challenge tag (e.g., `safest:<shortToken>:<quarterIndex>:<nonce>`), then pastes the URL into the dashboard for server-side API verification and attestation signing.

### (b) Anti-Gaming & Engagement Farm Mitigation
Pure vanity metrics (likes, raw impressions) are trivially botted and **never** count in isolation. Qualitative qualification (`B12`) combines multiple independent signals:
- **On-chain truth anchor (highest weight):** Minimum unique on-chain counterparties over trailing 30 days, active sealed LP depth, and non-zero trading activity queried from live RPC/indexer data.
- **Social account & engagement hygiene:** Account age floor, verified project handle continuity across quarters, duplicate-content / copy-paste spam rejection, and anomaly detection on bursty bot accounts.
- **Public auditability:** Every attested update's envelope and post links are visible on the token page so holders can spot hollow spam and use `CTOGovernor` to replace an inactive or gaming creator.

### (c) Pricing & Access Tier
- **Base Attestation Free:** Basic quarterly `updateHash` formatting, external-post verification, and on-chain `BoostVault.postUpdate` publishing remain **free** so safety/accountability is never paywalled.
- **Optional Paid / TWAB-Gated Pro Tier:** Multi-channel scheduling queues, campaign analytics, team seats, and automated milestone posts can be offered as an optional SaaS subscription or **TWAB-gated Genesis token utility perk** (§7.6).

### (d) Creator Privacy Model
- **Pseudonymous by default:** Creators never provide KYC or legal identity to use attestations.
- **Public Mode (default for project handles):** Stores public project social URLs (`postUrl`) in the envelope so holders can click through directly.
- **Privacy-Preserving Commitment Mode (opt-in):** Stores only `handleCommitment = keccak256(platform || handle || creatorSalt)` and `attesterSig` in the public JSON envelope (omitting raw personal handle/URL), allowing the attester to certify continuity and account-age thresholds without publicly linking a pseudonymous deployer wallet to a personal identity.

---

## 4. Architecture & Security Controls

1. **Zero Custody & Zero Contract Privilege:** The attestation service holds **only** a dedicated low-privilege signing key (`ATTESTER_SIGNER`) used to sign off-chain JSON envelopes. It never holds user funds, never receives private wallet keys, and has zero write authority on any smart contract.
2. **Key Rotation & Transparency:** Attester public keys are published with valid-from / valid-until timestamps so historical envelopes remain verifiable forever even after routine signing key rotation.
3. **OAuth Token Isolation:** Third-party social OAuth tokens are encrypted at rest with per-tenant envelope encryption, scoped to least-privilege post/read permissions, and revocable in one click.
4. **Failure Isolation:** If the attestation service experiences downtime, creators can still submit standard raw `bytes32` update hashes directly to `BoostVault.postUpdate` on-chain so quarterly qualification can never be blocked by off-chain infrastructure.

---

## 5. Phased Implementation Roadmap

- **Phase A (Zero-Backend Helper):** Client-side `CreatorUpdateV1` JSON builder + deterministic `keccak256` hash generator integrated into the existing `ProtocolActionsPanel` `BoostVault.postUpdate` form on `/token/{chainId}/{address}`, plus rendering decoded update timelines.
- **Phase B (Attestation Signer Service):** Lightweight Rust/Cloudflare Worker service verifying external signed posts (X/Farcaster/GitHub), issuing signed envelopes, pinning to content-addressed storage, and computing transparent creator credibility scores for `CTOGovernor` candidates.
- **Phase C (Full Publishing Utility):** Optional OAuth multi-channel scheduler, campaign analytics, and Genesis token TWAB-gated pro tiers (§7.6).
