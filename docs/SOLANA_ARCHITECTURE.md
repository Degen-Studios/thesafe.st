# TheSafe.st Solana (SVM) Architecture Specification (Post-EVM Mainnet)

> **Status:** Architectural blueprint for Whitepaper [WHITEPAPER.md](WHITEPAPER.md) §4.9, §8.0 (Solana Profile), and §8.7. **Solana is NOT yet admitted**; launches on Solana remain disabled until every requirement in Section 8 below passes independent implementation, mainnet routing verification, and security audit.
> **Compliance Disclosure:** Launches remain **rug-resistant** by verifiable on-chain program invariants and are **never risk-free**.

---

## 1. Guiding Parity & Non-Negotiable SVM Rules

Solana uses a separate native program set and an independent per-chain token supply (zero v1 bridging, §8.4). Every EVM safety invariant must hold with a verified SVM equivalent:

| Invariant | EVM v1 (`SafeSuperToken v1`) | Solana SVM Equivalent |
| --- | --- | --- |
| **Immutability** | Non-upgradeable bytecode, zero proxy, zero owner | All first-party programs have upgrade authority permanently revoked (`--final`); mint has **no `PermanentDelegate`** and **no `FreezeAuthority`**. |
| **Transfer Enforcement** | ERC-20 `_update` checks W1, opening caps, lockups | Token-2022 `TransferHook` executed by Token-2022 on every transfer. **Never dropped to obtain a listing.** |
| **Whale Wall (W1)** | `1.00%` of chain supply (`0.50%` opening phase) | Enforced inside `TransferHook` against immutable exempt PDA list (`curve`, `lp_adapter`, `fdc`, `treasury`, `pool_vault`, `burn`). |
| **Bounded Lot Storage** | 32 daily buckets + FIFO sell (max 16 buckets/sell) | Per-wallet `WalletLotState` PDA (`["lot", mint, owner]`) fixed-size ring buffer (32 daily slots, bounded compute per instruction). |
| **Bonding Curve** | Immutable `BondingCurve` (virtual reserves, 3% impact cap) | First-party immutable `safest_curve` program holding WSOL/SOL reserves until atomic graduation. **Never Meteora DBC or Raydium LaunchLab.** |
| **Sealed Liquidity** | `UniswapV4Adapter` (NFT custody, no withdraw) | First-party keyless `safest_lp_adapter` holding LP/NFT with deposit-only adds and FDC-only fee claims. **Never Raydium Burn & Earn.** |
| **Fee Asset Rail** | Native ETH fees (no swap-in-transfer) | Native WSOL fees unwrapped to SOL; zero swaps inside `TransferHook`. |
| **Cross-Chain Identity** | `SiblingRegistry` (CREATE2 + EIP-712 external link) | On-chain `safest_sibling_registry` verifying original EVM deployer EIP-712 signatures via Solana's `secp256k1` recover precompile. |

---

## 2. First-Party Program Suite (Zero Upgrade Authority)

All six first-party programs are written in Rust (Anchor or zero-copy Pinocchio for minimal compute overhead) and compiled reproducibly (`solana-verify`), with upgrade authority revoked at deployment:

1. **`safest_factory`**: Permissionless suite launcher. Initializes Token-2022 mint (with `TransferHook` extension, zero `MintAuthority` after initial 1B mint to `safest_curve`, zero `FreezeAuthority`, zero `PermanentDelegate`), initializes PDAs, and appends immutable launch record to `safest_sibling_registry`.
2. **`safest_transfer_hook`**: Implements SPL Transfer Hook Interface (`spl_transfer_hook_interface::instruction::Execute`). Enforces W1 whale wall (`100 bps`), opening-phase caps (`50 bps` wallet, `25 bps` tx, slot-based per-wallet/per-slot limits), and bounded 32-bucket FIFO lockup ramp.
3. **`safest_curve`**: Immutable virtual-reserve bonding curve matching EVM `CurveMathLib` (`Micro`, `Standard`, `Deep` equivalents denominated in SOL/WSOL), `300 bps` max single-trade impact cap, WSOL fee collection, and single-tx atomic graduation into `safest_lp_adapter`.
4. **`safest_lp_adapter`** (§4.9): Keyless sealed custody PDA holding the graduated pool's LP tokens or concentrated-liquidity position NFT. Exposes ONLY:
   - `deposit_sealed_position` (callable once by `safest_curve` at graduation)
   - `collect_fees` (callable ONLY by `safest_fdc` PDA signer; enforces `liquidity_after >= liquidity_before` and unchanged owner/ticks)
   - `add_liquidity` (callable ONLY by `safest_fdc` PDA signer; deposit-only increase with non-zero `min_liquidity` floor; zero decrease, withdraw, reposition, or auto-compound paths)
5. **`safest_fdc` & `safest_treasury`**: Keyless Fee Disbursement and Autonomous T1/T2/T3 Treasury PDAs enforcing the 6-month declining Creator Fee Window, POL compounding (`add_liquidity`), and 1-hour T2 treasury-outflow circuit breaker (buys are never closed).
6. **`safest_sibling_registry`**: Append-only launch and cross-chain link PDA store (no admin, no delete, no edit).

---

## 3. Bounded PDA Layout & Transaction Size Budget

Solana transactions face a `1,232`-byte packet ceiling (mitigable via Address Lookup Tables on v0 transactions) and `200,000` default compute units per instruction:

- **Fixed-Size `WalletLotState` PDA (`["lot", mint, owner]`):**
  - Header (`80 bytes`): `owner`, `free_balance`, `last_buy_slot`, `twab_cumulative`, `last_twab_ts`, `bucket_count`, `first_hold_ts`.
  - Daily bucket ring (`32 * 24 = 768 bytes`): `(day_index: u32, amount: u64, unlocked_hint: u64)` aligned zero-copy struct.
  - Boost cohort ring (`13 * 16 = 208 bytes`): monthly purchase cohorts for Birthday Boost.
  - Total PDA size: `~1,088 bytes` (single rent-exempt account, zero realloc on buys/sells, `O(1)` lookup, bounded `<= 16` loop iterations per sell, `< 25,000 CU`).
- **`ExtraAccountMetaList` Discipline:** Keep `TransferHook` extra accounts to `<= 4` static/PDA metas (`mint_config`, `src_lot_pda`, `dst_lot_pda`, `exempt_list`) so DEX swap transactions (Orca/Raydium + Jupiter) stay comfortably inside Solana's `1,232`-byte tx limit and `64` account-lock limit.
- **Buyer-Initiated PDA Creation:** `safest_curve` and first-party swap routers initialize the recipient's `WalletLotState` PDA on first buy; third-party transfers to a wallet at the 32-bucket cap revert cleanly (matching §2.4).

---

## 4. DEX Venue Admission Ladder & Prohibitions (§8.0)

`safest_lp_adapter` is ALWAYS the sealed principal custodian across every venue tier:

1. **Preferred Public Venue: Orca Whirlpools V2 (WSOL pair)**
   - **Hard Gate:** Used ONLY after (a) Orca issues a `TokenBadge` for our `TransferHook` mint, (b) a live mainnet **Jupiter** quote for the hooked mint succeeds without `TOKEN_NOT_TRADABLE`, and (c) full swap + hook remaining accounts fit inside Solana transaction size limits.
   - **Disclosed Residual Risk:** Orca's Whirlpool program remains upgradeable; disclosed in §9.2.
2. **Backup Public Venue: Raydium CPMM or Full-Range CLMM**
   - Used ONLY if Raydium registers the hooked mint and Jupiter routes it.
   - **Forbidden:** Never use Raydium Burn & Earn as LP custodian (transferable Fee Key NFT; no documented post-lock deposit-only add path).
3. **Sovereign Fallback: First-Party Immutable AMM + Dashboard Swap**
   - If third-party aggregators refuse the `TransferHook`, graduate into our own immutable constant-product AMM (upgrade authority revoked) paired with a direct swap UI on `thesafe.st`. Weaker Phantom/Jupiter discovery is explicitly accepted rather than weakening transfer-hook safety.
4. **Explicitly Forbidden Launchpads:** Meteora Dynamic Bonding Curve (takes and revokes hook authority at graduation) and Raydium LaunchLab (rejects `TransferHook` mints).

---

## 5. Native WSOL Fee Rail & Slot-Based Opening Phase

- **WSOL Fee Capture:** All curve trades and first-party swaps collect platform (`20 bps`), POL (`30 bps`), Holder Boost (`10 bps`), and creator (`0` to `200 bps`) fees directly on the WSOL leg and unwrap to SOL as needed. Zero swaps occur inside `TransferHook`. Token-side fee accrual on third-party pools goes to `safest_fdc` escrow and swaps to WSOL in a separate permissionless call with a mandatory `min_out` slippage floor.
- **Slot Timing Review (Required Before Admission):** Solana produces ~`400 ms` slots (`~2.5` slots/sec) with leader-scheduled Jito/stake-weighted QoS ordering. Before locking opening-phase values:
  - Express "one buy per wallet per block" as a configurable `min_slots_between_opening_buys` (e.g., `5` slots = `~2 s`, matching Base's `2 s` block cadence).
  - Cap per-slot aggregate opening buy volume proportionally (`~10` to `15 bps/slot`) to match Base (`50 bps / 2s`) and Robinhood Chain (`15 bps / 250ms`).

---

## 6. Cross-Chain Sibling Linking (EVM <-> Solana, §8.7)

Matches `SiblingRegistry.sol`'s already-deployed EIP-712 schema on EVM (`EXTERNAL_SIBLING_TYPEHASH`):

```text
RecordExternalSibling(
  bytes32 launchId,
  uint256 externalChainId,
  bytes32 externalMint,
  bytes32 externalProgram,
  uint256 nonce,
  uint256 deadline
)
```

1. **Preferred Flow (Option B, Single EVM Deployer Wallet):**
   - On Solana, the original EVM deployer signs an EIP-712 typed message binding `(evm_chain_id, launch_id, solana_mint, safest_factory_program, nonce, deadline)`.
   - Anyone submits the transaction to `safest_sibling_registry::link_evm_origin`, which verifies the signature on-chain using Solana's native `Ed25519` / **`Secp256k1` precompile instruction introspection** and records the immutable reverse link.
   - Simultaneously, anyone submits the matching deployer EIP-712 signature to EVM `SiblingRegistry.recordExternalSibling(...)` (`externalChainId = 101` for Solana Mainnet), completing the bidirectional cryptographic link.
2. **Replay & Domain Separation:** Every message includes both chain IDs, the exact factory/registry domain separator, monotonic deployer `nonce`, and unix `deadline`.

---

## 7. Open Engineering Record: Solana W2 Mint-and-Dilute

Token-2022 `TransferHook` executes *after* balances are debited/credited and **cannot alter transfer amounts or mint new tokens** once `MintAuthority` is revoked (which is mandatory for zero-admin supply immutability).
- **Recommended v1 SVM Resolution (Matching EVM v1):** EVM `SafeSuperToken v1` ships with **strict fixed 1B supply (zero mint authority)** and enforces W1 via hard transfer-in revert (since v1 has zero bridging, W2 has no trigger path in v1). Solana v1 should mirror this exact zero-mint, revert-only W1 invariant, leaving W2 deferred alongside a future audited `LotBridge` (§8.4).

---

## 8. Solana Chain Admission Checklist (§8.0 Gate)

Solana launches remain disabled in the factory and dashboard until every box is verified:

- [ ] Reproducible builds and permanently revoked upgrade authorities verified on all 6 programs (`solana program show`).
- [ ] Token-2022 mint verified with `TransferHook` active, zero `MintAuthority`, zero `FreezeAuthority`, zero `PermanentDelegate`.
- [ ] Transfer-hook enforcement tested across direct transfers, CPI transfers, and DEX pool swaps (zero bypass paths).
- [ ] Bounded PDA compute and `1,232`-byte tx-size benchmarks verified under worst-case 32-bucket wallet states.
- [ ] Live mainnet Orca `TokenBadge` + live Jupiter quote verified (or Raydium/own-AMM fallback ratified).
- [ ] Slot timing and leader ordering review documented and opening-phase slot caps locked.
- [ ] Bidirectional EIP-712 `SiblingRegistry` link tested end-to-end between Base and Solana Devnet/Mainnet.
- [ ] Independent external security audit completed with all Critical, High, and Medium findings resolved.
