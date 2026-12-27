// apps/web/tests/unit/live-ticker.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import type { LaunchRow, StreamEvent, TradeRow } from '../../src/lib/api.ts';
import { historyTickerItems, mergeTicker, tickerItemFromStreamEvent, type TickerItem } from '../../src/lib/protocol/liveTicker.ts';

const TOKEN_A = '0x' + 'a1'.repeat(20);
const TOKEN_B = '0x' + 'b2'.repeat(20);
const TX_A = '0x' + 'c3'.repeat(32);

function streamEvent(extra: Partial<StreamEvent>): StreamEvent {
	return {
		eventType: 'trade',
		chainId: 8453,
		token: TOKEN_A,
		txHash: TX_A,
		blockNumber: 100,
		payload: {},
		...extra
	};
}

function tradeRow(chainId: number, token: string, extra: Partial<TradeRow> = {}): TradeRow {
	return {
		id: 1,
		chain_id: chainId,
		token,
		side: 'buy',
		trader: '0x' + 'd4'.repeat(20),
		eth_amount: '1000000000000000',
		token_amount: '500000000000000000000',
		impact_bps: 12,
		tx_hash: TX_A,
		log_index: 0,
		block_number: 100,
		block_timestamp: 1_000,
		...extra
	};
}

function launchRow(chainId: number, token: string, extra: Partial<LaunchRow> = {}): LaunchRow {
	return {
		chain_id: chainId,
		launch_id: '0x' + 'f0'.repeat(32),
		token,
		name: token.slice(0, 8),
		symbol: 'TKN',
		curve: '0x' + 'c1'.repeat(20),
		lp_adapter: '0x' + 'c2'.repeat(20),
		fdc: '0x' + 'c3'.repeat(20),
		treasury: '0x' + 'c4'.repeat(20),
		boost_vault: '0x' + 'c5'.repeat(20),
		governor: '0x' + 'c6'.repeat(20),
		deployer: '0x' + 'c7'.repeat(20),
		venue: 0,
		preset: 1,
		lockup_period: 604_800,
		buy_creator_fee_bps: 100,
		sell_creator_fee_bps: 100,
		graduated: false,
		graduated_at: null,
		v4_pool_id: null,
		v2_pair: null,
		eth_raised: '0',
		volume_eth: '0',
		trade_count: 0,
		deployed_block: 50,
		deployed_timestamp: 900,
		...extra
	};
}

describe('tickerItemFromStreamEvent', () => {
	it('maps a trade event to a buy with the ETH amount', () => {
		const item = tickerItemFromStreamEvent(
			streamEvent({ payload: { side: 'buy', ethAmount: '1000000000000000' } })
		);
		assert.ok(item);
		assert.equal(item.kind, 'buy');
		assert.equal(item.id, `${TX_A}-trade-${TOKEN_A}`);
		assert.equal(item.chainId, 8453);
		assert.equal(item.token, TOKEN_A);
		assert.equal(item.ethWei, '1000000000000000');
		assert.equal(item.blockNumber, 100);
		assert.equal(item.timestamp, null);
	});

	it('maps a sell side and defaults a missing side to buy', () => {
		const sell = tickerItemFromStreamEvent(streamEvent({ payload: { side: 'sell' } }));
		assert.equal(sell?.kind, 'sell');
		const missing = tickerItemFromStreamEvent(streamEvent({ payload: {} }));
		assert.equal(missing?.kind, 'buy');
	});

	it('leaves ethWei null when the payload amount is not a string', () => {
		const item = tickerItemFromStreamEvent(streamEvent({ payload: { ethAmount: 42 } }));
		assert.equal(item?.ethWei, null);
	});

	it('maps launch and graduation events', () => {
		const launch = tickerItemFromStreamEvent(streamEvent({ eventType: 'launch_registered' }));
		assert.equal(launch?.kind, 'launch');
		assert.equal(launch?.id, `${TX_A}-launch_registered-${TOKEN_A}`);
		const grad = tickerItemFromStreamEvent(streamEvent({ eventType: 'graduated' }));
		assert.equal(grad?.kind, 'graduated');
	});

	it('ignores events the ticker does not show', () => {
		assert.equal(tickerItemFromStreamEvent(streamEvent({ eventType: 'pool_registered' })), null);
		assert.equal(tickerItemFromStreamEvent(streamEvent({ eventType: 'CohortForfeited' })), null);
	});

	it('builds an id with empty parts when tx hash or token is missing', () => {
		const item = tickerItemFromStreamEvent(streamEvent({ txHash: undefined, token: undefined }));
		assert.equal(item?.id, '-trade-');
		assert.equal(item?.token, '');
	});
});

describe('historyTickerItems', () => {
	const launchA = launchRow(8453, TOKEN_A, { deployed_block: 50, deployed_timestamp: 900, eth_raised: '2000000000000000000' });
	const launchB = launchRow(4663, TOKEN_B, { deployed_block: 40, deployed_timestamp: 1_100 });
	const trades = new Map<string, readonly TradeRow[]>([
		[
			`8453-${TOKEN_A.toLowerCase()}`,
			[
				tradeRow(8453, TOKEN_A, { block_number: 100, block_timestamp: 1_000, side: 'buy', eth_amount: '1000000000000000' }),
				tradeRow(8453, TOKEN_A, { id: 2, block_number: 101, block_timestamp: 1_010, side: 'sell', eth_amount: '500000000000000' })
			]
		],
		[
			`4663-${TOKEN_B.toLowerCase()}`,
			[tradeRow(4663, TOKEN_B, { id: 3, block_number: 200, block_timestamp: 2_000, side: 'buy', eth_amount: '2000000000000000' })]
		]
	]);

	it('builds one launch item per row plus buy and sell items', () => {
		const items = historyTickerItems([launchA, launchB], trades);
		assert.equal(items.length, 5);
		// Timestamps: 2000 (B buy), 1100 (B launch), 1010 (A sell), 1000 (A buy), 900 (A launch).
		assert.deepEqual(
			items.map((i) => i.kind),
			['buy', 'launch', 'sell', 'buy', 'launch']
		);
		assert.deepEqual(items.map((i) => i.token), [TOKEN_B, TOKEN_B, TOKEN_A, TOKEN_A, TOKEN_A]);
	});

	it('sorts by timestamp descending, then block number descending', () => {
		const items = historyTickerItems([launchA, launchB], trades);
		const stamps = items.map((i) => i.timestamp);
		for (let i = 1; i < stamps.length; i += 1) {
			assert.ok((stamps[i - 1] ?? 0) >= (stamps[i] ?? 0));
		}
		assert.equal(items[0]?.blockNumber, 200); // Newest trade first.
		assert.equal(items.at(-1)?.kind, 'launch'); // Oldest deployment last.
		assert.equal(items.at(-1)?.token, TOKEN_A);
	});

	it('carries launch and trade figures into the items', () => {
		const items = historyTickerItems([launchA], trades);
		const launchItem = items.find((i) => i.kind === 'launch');
		assert.equal(launchItem?.ethWei, '2000000000000000000');
		assert.equal(launchItem?.timestamp, 900);
		assert.equal(launchItem?.blockNumber, 50);
		const sellItem = items.find((i) => i.kind === 'sell');
		assert.equal(sellItem?.ethWei, '500000000000000');
	});

	it('returns launch items when there is no trade history', () => {
		const items = historyTickerItems([launchA, launchB], new Map());
		assert.deepEqual(
			items.map((i) => i.kind),
			['launch', 'launch']
		);
		assert.equal(items[0]?.token, TOKEN_B);
	});
});

describe('mergeTicker', () => {
	const liveItem: TickerItem = {
		id: `${TX_A}-trade-${TOKEN_A}`,
		kind: 'buy',
		chainId: 8453,
		token: TOKEN_A,
		ethWei: '1000000000000000',
		blockNumber: 100,
		timestamp: null
	};
	const historyItem: TickerItem = {
		id: `${TX_A}-trade-${TOKEN_A}`,
		kind: 'buy',
		chainId: 8453,
		token: TOKEN_A,
		ethWei: '1000000000000000',
		blockNumber: 100,
		timestamp: 1_000
	};
	const historySell: TickerItem = {
		id: 'other-trade',
		kind: 'sell',
		chainId: 8453,
		token: TOKEN_A,
		ethWei: '500000000000000',
		blockNumber: 101,
		timestamp: 1_010
	};

	it('returns the last history events when there are no live items', () => {
		const merged = mergeTicker([], [historySell, historyItem], 12);
		assert.deepEqual(merged, [historySell, historyItem]);
	});

	it('puts live items first in their given order', () => {
		const merged = mergeTicker([liveItem], [historyItem, historySell], 12);
		assert.deepEqual(merged, [liveItem, historySell]);
	});

	it('dedupes history items by id', () => {
		const merged = mergeTicker([liveItem], [historyItem], 12);
		assert.deepEqual(merged, [liveItem]);
	});

	it('dedupes a history trade against a live trade with the same chain, token, kind, and block', () => {
		const sameBlockDifferentId: TickerItem = { ...historyItem, id: 'different-id', timestamp: 1_000 };
		const merged = mergeTicker([liveItem], [sameBlockDifferentId], 12);
		assert.deepEqual(merged, [liveItem]);
	});

	it('keeps history trades that differ in kind or block', () => {
		const merged = mergeTicker([liveItem], [historySell, { ...historyItem, id: 'other-buy', blockNumber: 102 }], 12);
		assert.equal(merged.length, 3);
	});

	it('caps the merged list at the limit', () => {
		const live: TickerItem[] = Array.from({ length: 5 }, (_, i) => ({
			id: `live-${i}`,
			kind: 'buy',
			chainId: 8453,
			token: TOKEN_A,
			ethWei: null,
			blockNumber: 200 + i,
			timestamp: null
		}));
		const history: TickerItem[] = Array.from({ length: 10 }, (_, i) => ({
			id: `hist-${i}`,
			kind: 'graduated',
			chainId: 4663,
			token: TOKEN_B.slice(0, -2) + String(10 + i),
			ethWei: null,
			blockNumber: i,
			timestamp: i
		}));
		const merged = mergeTicker(live, history, 6);
		assert.equal(merged.length, 6);
		assert.deepEqual(merged.slice(0, 5), live);
		assert.equal(merged[5]?.id, 'hist-0');
		const capped = mergeTicker(live, history);
		assert.equal(capped.length, 12);
	});
});