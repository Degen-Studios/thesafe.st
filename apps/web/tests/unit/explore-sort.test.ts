// apps/web/tests/unit/explore-sort.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import type { LaunchRow } from '../../src/lib/api.ts';
import { PLATFORM_TOKEN_ADDRESS, PROTOCOL_CONSTANTS } from '../../src/lib/protocol/chains.ts';
import { pinPlatformToken } from '../../src/lib/protocol/explorePin.ts';
import { curveMarketCapWei, sortLaunches, type ExploreSort } from '../../src/lib/protocol/exploreSort.ts';

const MAINNET = [8453, 4663];
const SAFEST = PLATFORM_TOKEN_ADDRESS.toLowerCase();
const WEI = 10n ** 18n;

// Row helper mirrors explore-pin.test.ts: a complete LaunchRow with the
// fields under test overridden per case.
function row(chainId: number, token: string, extra: Partial<LaunchRow> = {}): LaunchRow {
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
		lockup_period: 7 * 86_400,
		buy_creator_fee_bps: 100,
		sell_creator_fee_bps: 100,
		graduated: false,
		graduated_at: null,
		v4_pool_id: null,
		v2_pair: null,
		eth_raised: '0',
		volume_eth: '0',
		trade_count: 0,
		deployed_block: 0,
		deployed_timestamp: 0,
		...extra
	};
}

const r1 = row(8453, '0x' + 'a1'.repeat(20), {
	deployed_timestamp: 100,
	deployed_block: 10,
	volume_eth: '10',
	eth_raised: '0'
});
const r2 = row(8453, '0x' + 'a2'.repeat(20), {
	deployed_timestamp: 300,
	deployed_block: 30,
	volume_eth: '5',
	eth_raised: String(2n * WEI)
});
const r3 = row(8453, '0x' + 'a3'.repeat(20), {
	deployed_timestamp: 200,
	deployed_block: 20,
	volume_eth: '90',
	eth_raised: String(6n * WEI)
});
// Ties r2 on timestamp and volume but sits one block lower.
const r4 = row(8453, '0x' + 'a4'.repeat(20), {
	deployed_timestamp: 300,
	deployed_block: 25,
	volume_eth: '5',
	eth_raised: '0'
});
const safestBase = row(8453, SAFEST, {
	symbol: 'SAFEST',
	deployed_timestamp: 50,
	deployed_block: 5,
	volume_eth: '1',
	eth_raised: '0'
});
const safestRh = row(4663, SAFEST, {
	symbol: 'SAFEST',
	deployed_timestamp: 250,
	deployed_block: 15,
	volume_eth: '0',
	eth_raised: '0'
});

const rows = [r1, r2, r3, r4];
const ids = (list: readonly LaunchRow[]) => list.map((r) => r.token.toLowerCase());

describe('sortLaunches', () => {
	it('orders by deployed timestamp descending, tie by block descending', () => {
		assert.deepEqual(ids(sortLaunches(rows, 'recent')), ids([r2, r4, r3, r1]));
	});

	it('orders by volume descending, tie by block descending', () => {
		assert.deepEqual(ids(sortLaunches(rows, 'volume')), ids([r3, r1, r2, r4]));
	});

	it('orders by curve market cap descending, tie by block descending', () => {
		assert.deepEqual(ids(sortLaunches(rows, 'marketcap')), ids([r3, r2, r4, r1]));
	});

	it('returns a new array and leaves the input untouched', () => {
		const input = [r3, r1];
		const out = sortLaunches(input, 'recent');
		assert.notEqual(out, input);
		assert.deepEqual(ids(input), ids([r3, r1]));
		assert.deepEqual(ids(out), ids([r3, r1]));
	});
});

describe('curveMarketCapWei', () => {
	it('grows with eth_raised on the standard preset', () => {
		const zero = curveMarketCapWei({ preset: 1, eth_raised: '0' });
		const one = curveMarketCapWei({ preset: 1, eth_raised: String(WEI) });
		const two = curveMarketCapWei({ preset: 1, eth_raised: String(2n * WEI) });
		const six = curveMarketCapWei({ preset: 1, eth_raised: String(6n * WEI) });
		assert.ok(zero > 0n);
		assert.ok(zero < one);
		assert.ok(one < two);
		assert.ok(two < six);
	});

	it('uses the preset virtual ETH reserve, defaulting unknown presets to standard', () => {
		// Micro (1.5 ETH virtual) starts smaller than Standard (3 ETH virtual),
		// Deep (6 ETH virtual) starts larger.
		assert.ok(
			curveMarketCapWei({ preset: 0, eth_raised: '0' }) <
				curveMarketCapWei({ preset: 1, eth_raised: '0' })
		);
		assert.ok(
			curveMarketCapWei({ preset: 2, eth_raised: '0' }) >
				curveMarketCapWei({ preset: 1, eth_raised: '0' })
		);
		assert.equal(
			curveMarketCapWei({ preset: 9, eth_raised: '0' }),
			curveMarketCapWei({ preset: 1, eth_raised: '0' })
		);
	});

	it('matches the constant-product formula with y0 = totalSupply * 25/24', () => {
		const v0 = 3n * WEI;
		const y0 = (PROTOCOL_CONSTANTS.totalSupply * 25n) / 24n;
		const vEth = v0 + 2n * WEI;
		const expected = (vEth * vEth * PROTOCOL_CONSTANTS.totalSupply) / (v0 * y0);
		assert.equal(curveMarketCapWei({ preset: 1, eth_raised: String(2n * WEI) }), expected);
	});
});

describe('pinPlatformToken after sortLaunches', () => {
	const all = { chainId: 'all', venue: 'all', graduated: 'all' };
	const sorts: ExploreSort[] = ['recent', 'volume', 'marketcap'];

	it('keeps the $SAFEST rows first for every sort', () => {
		const mixed = [r1, safestBase, r3, safestRh, r2, r4];
		for (const sort of sorts) {
			const out = pinPlatformToken(sortLaunches(mixed, sort), [], all, MAINNET);
			assert.equal(out[0].token, SAFEST);
			assert.equal(out[0].chain_id, 8453);
			assert.equal(out[1].token, SAFEST);
			assert.equal(out[1].chain_id, 4663);
			assert.equal(out.length, mixed.length);
		}
	});

	it('keeps the $SAFEST rows first under a single-chain filter too', () => {
		const mixed = [r2, safestRh, r4, safestBase, r3];
		const base = pinPlatformToken(sortLaunches(mixed, 'volume'), [], { ...all, chainId: '8453' }, MAINNET);
		assert.equal(base[0].token, SAFEST);
		assert.equal(base[0].chain_id, 8453);
		const rh = pinPlatformToken(sortLaunches(mixed, 'recent'), [], { ...all, chainId: '4663' }, MAINNET);
		assert.equal(rh[0].token, SAFEST);
		assert.equal(rh[0].chain_id, 4663);
	});
});