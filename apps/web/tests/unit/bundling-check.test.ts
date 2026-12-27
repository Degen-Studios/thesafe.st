// apps/web/tests/unit/bundling-check.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import type { TradeRow } from '../../src/lib/api.ts';
import {
	BUNDLING_MIN_WALLETS,
	BUNDLING_NEAR_CAP_BPS,
	detectBundledBuys,
	formatBundlingSpan
} from '../../src/lib/protocol/bundlingCheck.ts';
import { PROTOCOL_CONSTANTS } from '../../src/lib/protocol/chains.ts';

const TOTAL_SUPPLY_WEI = PROTOCOL_CONSTANTS.totalSupply;

// Real block timestamps are far from zero, and detectBundledBuys rejects
// non-positive timestamps, so every valid fixture offsets from this base.
const BASE = 1_700_000_000;

function pctWei(pct: number): bigint {
	return (TOTAL_SUPPLY_WEI * BigInt(Math.round(pct * 100))) / 10_000n;
}

const WALLET_A = '0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const WALLET_B = '0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const WALLET_C = '0xcccccccccccccccccccccccccccccccccccccccc';
const WALLET_D = '0xdddddddddddddddddddddddddddddddddddddddd';
const WALLET_UPPER = '0xAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

interface TradeOptions {
	readonly side?: 'buy' | 'sell';
	readonly trader: string;
	readonly amountWei: bigint;
	/** Seconds since the epoch; must be positive for the row to count. */
	readonly timestamp: number;
}

let nextId = 1;

function trade(opts: TradeOptions): TradeRow {
	return {
		id: nextId++,
		chain_id: 8453,
		token: '0x9999999999999999999999999999999999999999',
		side: opts.side ?? 'buy',
		trader: opts.trader,
		eth_amount: '0',
		token_amount: opts.amountWei.toString(),
		impact_bps: 0,
		tx_hash: `0x${nextId.toString(16).padStart(64, '0')}`,
		log_index: 0,
		block_number: 1_000 + nextId,
		block_timestamp: opts.timestamp
	};
}

describe('detectBundledBuys', () => {
	it('returns an unflagged result for empty trades', () => {
		const result = detectBundledBuys([]);
		assert.equal(result.flagged, false);
		assert.equal(result.walletCount, 0);
		assert.equal(result.combinedTokens, 0n);
		assert.equal(result.combinedSupplyBps, 0);
		assert.equal(result.spanSeconds, 0);
		assert.deepEqual(result.wallets, []);
	});

	it('returns an unflagged result for a non-positive total supply', () => {
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 10 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.25), timestamp: BASE + 20 })
		];
		assert.equal(detectBundledBuys(trades, 0n).flagged, false);
		assert.equal(detectBundledBuys(trades, -1n).flagged, false);
	});

	it('ignores buys below the near-cap share even when wallets cluster', () => {
		// Each wallet buys 0.10%, under the 0.20% near-cap threshold.
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.10), timestamp: BASE }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.10), timestamp: BASE + 10 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.10), timestamp: BASE + 20 })
		];
		assert.equal(detectBundledBuys(trades).flagged, false);
	});

	it('ignores invalid rows: sells, empty traders, zero amounts, bad timestamps', () => {
		const trades = [
			trade({ side: 'sell', trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ trader: '   ', amountWei: pctWei(0.25), timestamp: BASE + 1 }),
			trade({ trader: WALLET_B, amountWei: 0n, timestamp: BASE + 2 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.25), timestamp: 0 }),
			trade({ trader: WALLET_D, amountWei: pctWei(0.25), timestamp: Number.NaN })
		];
		assert.equal(detectBundledBuys(trades).flagged, false);
	});

	it('ignores one wallet buying near the cap several times', () => {
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE + 10 }),
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE + 20 })
		];
		assert.equal(detectBundledBuys(trades).flagged, false);
	});

	it('ignores two wallets near the cap within one minute', () => {
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 30 })
		];
		const result = detectBundledBuys(trades);
		assert.equal(result.flagged, false);
		assert.equal(result.walletCount, 0);
	});

	it('ignores three wallets near the cap but ten minutes apart', () => {
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 600 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.25), timestamp: BASE + 1200 })
		];
		assert.equal(detectBundledBuys(trades).flagged, false);
	});

	it('ignores three sells near the cap within one minute', () => {
		const trades = [
			trade({ side: 'sell', trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ side: 'sell', trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 10 }),
			trade({ side: 'sell', trader: WALLET_C, amountWei: pctWei(0.25), timestamp: BASE + 20 })
		];
		assert.equal(detectBundledBuys(trades).flagged, false);
	});

	it('flags three wallets at 0.25% each within two minutes and resists snapshot corruption', () => {
		// Input is deliberately unsorted and carries a late buy from WALLET_B at
		// BASE+500, outside the flagged window. A shallow-copy implementation would
		// mutate the stored snapshot when evicting early buys, so every wallet must
		// still report its original in-window totals.
		const trades = [
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 500 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.25), timestamp: BASE + 120 }),
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE + 60 }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE })
		];
		const result = detectBundledBuys(trades);
		assert.equal(result.flagged, true);
		assert.equal(result.walletCount, 3);
		assert.equal(result.combinedSupplyBps, 75);
		assert.equal(result.combinedTokens, pctWei(0.75));
		assert.equal(result.spanSeconds, 120);
		// Equal token amounts sort by address ascending: a, b, c.
		assert.deepEqual(
			result.wallets.map((w) => w.address),
			[WALLET_A, WALLET_B, WALLET_C]
		);
		for (const wallet of result.wallets) {
			assert.equal(wallet.tokensBought, pctWei(0.25));
			assert.equal(wallet.supplyBps, 25);
			assert.equal(wallet.buyCount, 1);
		}
	});

	it('flags accurately when the input is newest-first', () => {
		const trades = [
			trade({ trader: WALLET_C, amountWei: pctWei(0.22), timestamp: BASE + 90 }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 30 }),
			trade({ trader: WALLET_A, amountWei: pctWei(0.30), timestamp: BASE })
		];
		const result = detectBundledBuys(trades);
		assert.equal(result.flagged, true);
		assert.equal(result.walletCount, 3);
		assert.equal(result.combinedSupplyBps, 77);
		assert.equal(result.spanSeconds, 90);
		// Sorted by tokensBought desc: a (30), b (25), c (22).
		assert.deepEqual(
			result.wallets.map((w) => w.address),
			[WALLET_A, WALLET_B, WALLET_C]
		);
		assert.deepEqual(
			result.wallets.map((w) => w.supplyBps),
			[30, 25, 22]
		);
	});

	it('flags a split wallet that stays under the cap per buy', () => {
		// WALLET_D buys 0.12% twice (0.24% combined, above the 0.20% near-cap)
		// while WALLET_A and WALLET_B each buy 0.25% once.
		const trades = [
			trade({ trader: WALLET_D, amountWei: pctWei(0.12), timestamp: BASE }),
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE + 60 }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 120 }),
			trade({ trader: WALLET_D, amountWei: pctWei(0.12), timestamp: BASE + 180 })
		];
		const result = detectBundledBuys(trades);
		assert.equal(result.flagged, true);
		assert.equal(result.walletCount, 3);
		assert.equal(result.combinedSupplyBps, 74);
		assert.equal(result.spanSeconds, 180);
		const split = result.wallets.find((w) => w.address === WALLET_D);
		assert.ok(split);
		assert.equal(split.tokensBought, pctWei(0.24));
		assert.equal(split.supplyBps, 24);
		assert.equal(split.buyCount, 2);
	});

	it('lowercases trader addresses so mixed-case duplicates merge', () => {
		// WALLET_UPPER differs from WALLET_A only by case. Lowercasing must merge
		// them into one wallet; otherwise this would report four wallets.
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.25), timestamp: BASE }),
			trade({ trader: WALLET_UPPER, amountWei: pctWei(0.25), timestamp: BASE + 30 }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.25), timestamp: BASE + 60 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.25), timestamp: BASE + 90 })
		];
		const result = detectBundledBuys(trades);
		assert.equal(result.flagged, true);
		assert.equal(result.walletCount, 3);
		assert.equal(result.wallets[0].address, WALLET_A);
		assert.equal(result.wallets[0].buyCount, 2);
		assert.equal(result.wallets[0].tokensBought, pctWei(0.50));
	});

	it('keeps the strongest window: most wallets, then most tokens, then tightest span', () => {
		// Window 1 (BASE..BASE+120): four wallets at 0.21% each = 84 bps over 120s.
		// Window 2 (BASE+1000..BASE+1060): three wallets at 0.30% each = 90 bps over 60s.
		const trades = [
			trade({ trader: WALLET_A, amountWei: pctWei(0.21), timestamp: BASE }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.21), timestamp: BASE + 40 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.21), timestamp: BASE + 80 }),
			trade({ trader: WALLET_D, amountWei: pctWei(0.21), timestamp: BASE + 120 }),
			trade({ trader: WALLET_A, amountWei: pctWei(0.30), timestamp: BASE + 1000 }),
			trade({ trader: WALLET_B, amountWei: pctWei(0.30), timestamp: BASE + 1030 }),
			trade({ trader: WALLET_C, amountWei: pctWei(0.30), timestamp: BASE + 1060 })
		];
		const result = detectBundledBuys(trades);
		assert.equal(result.flagged, true);
		// Most wallets wins even though the tokens are smaller and the span wider.
		assert.equal(result.walletCount, 4);
		assert.equal(result.combinedSupplyBps, 84);
		assert.equal(result.spanSeconds, 120);
	});

	it('exposes the documented constants used by the detection', () => {
		assert.equal(BUNDLING_MIN_WALLETS, 3);
		assert.equal(BUNDLING_NEAR_CAP_BPS, 20);
	});
});

describe('formatBundlingSpan', () => {
	it('reads sub-minute spans as under 1 minute', () => {
		assert.equal(formatBundlingSpan(0), 'under 1 minute');
		assert.equal(formatBundlingSpan(59), 'under 1 minute');
		assert.equal(formatBundlingSpan(Number.NaN), 'under 1 minute');
		assert.equal(formatBundlingSpan(Number.POSITIVE_INFINITY), 'under 1 minute');
	});

	it('uses the singular minute for one-minute spans', () => {
		assert.equal(formatBundlingSpan(60), '1 minute');
		assert.equal(formatBundlingSpan(89), '1 minute');
	});

	it('pluralizes minute counts above one', () => {
		assert.equal(formatBundlingSpan(120), '2 minutes');
		assert.equal(formatBundlingSpan(180), '3 minutes');
		assert.equal(formatBundlingSpan(300), '5 minutes');
	});
});