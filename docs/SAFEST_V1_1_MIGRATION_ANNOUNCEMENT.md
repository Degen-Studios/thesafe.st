# $SAFEST v1 to v1.1 Migration Announcement

> **Status:** ANNOUNCEMENT. Migration opens when the v1.1 $SAFEST vault goes live on Base. The live migration page is at `/migrate` on the web app.
> **Compliance Disclosure:** v1.1 $SAFEST is **rug-resistant** by verifiable on-chain design and is **never risk-free**. Migration is a one-to-one token exchange, never a yield, dividend, or profit instrument.

---

## What Is Happening

$SAFEST (TheSafest) launched as v1 on Base Mainnet (`8453`) and Robinhood Chain (`4663`) at the CREATE2 address `0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D`. v1.1 is the next generation of the same token: same community, same fixed 1B supply, upgraded mechanics.

Holders of v1 $SAFEST on Base can exchange their tokens for v1.1 $SAFEST one to one through a permissionless on-chain vault. Nothing about your holdings changes except the contract you hold.

## What Changes In v1.1

1. **Curve share drops from 83.3% to 50%.** More of every buy reaches the permanent pool, so graduations move faster and the curve behaves less like an extraction ramp.
2. **Velocity lockup.** Tokens bought during rapid buying surges lock longer, scaling within the 3 to 14 day range before unlocking steadily. The unlock tracker on every token page shows exactly what is unlocked and when.
3. **Opening caps stay in force until 25% of the curve is sold.** Sniping at launch stays suppressed for longer.
4. **Single-chain focus.** v1.1 $SAFEST lives on Base, with one clean market and one migration vault.

## Migration Rules (All Enforced On-Chain)

- **1:1 permissionless burn-to-claim.** Burn v1 $SAFEST, receive the same amount of v1.1 $SAFEST. No application, no approval request to any team.
- **Unlocked on claim.** Your v1.1 tokens are sellable the moment you claim them. No new lockup is attached.
- **Zero admin keys, zero off-chain snapshots, zero deadline.** The contract is the only rule. Nobody can freeze, claw back, or reprice your claim.
- **Pre-launch cutoff cap.** An on-chain cutoff records eligible balances at launch time, which prevents post-launch arbitrage claims against the v1.1 supply.
- **Robinhood Chain is unaffected.** v1 $SAFEST on Robinhood Chain (`4663`) keeps trading normally and is not part of the migration.

## How To Migrate

1. Open the migration page: `/migrate` on the web app.
2. Connect the wallet that holds v1 $SAFEST on Base.
3. Confirm your v1 balance, then approve and claim. The first migration sends one approve transaction, then one burn-and-claim transaction. Both run on Base and are verifiable on BaseScan.
4. You can claim to your wallet or send the v1.1 tokens directly to any recipient address.

The vault and v1.1 token addresses are published on the migration page as soon as deployment is confirmed. Until then, the page still shows your v1 balance and the claim buttons switch on automatically once the vault is live.

## Questions Holders Ask

**Do I need to do anything before the vault goes live?**
No. There is no snapshot, no deadline, and no registration step. Your v1 balance is what it is, and the contract reads it directly when you claim.

**What happens to v1 $SAFEST after I migrate?**
The v1 tokens you burn are removed from circulation. The remaining v1 supply keeps trading on its existing markets.

**Can the team stop my migration?**
No. The vault has no admin keys. Migration is a public contract call that anyone can execute, and the rules cannot be changed after deployment.

**Is migrating or holding $SAFEST risk-free? Not at all.**
This token and protocol are never risk-free. v1.1 $SAFEST is designed to be rug-resistant through verifiable on-chain invariants, but market risk, smart-contract risk, and liquidity risk always remain.

---

*Links: migration page `/migrate`, token page for v1 $SAFEST on Base, whitepaper `docs/WHITEPAPER.md`, genesis charter `docs/GENESIS_TOKEN_CHARTER.md`.*