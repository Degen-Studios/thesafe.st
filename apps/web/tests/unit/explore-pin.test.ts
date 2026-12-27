// apps/web/tests/unit/explore-pin.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import type { LaunchRow } from '../../src/lib/api.ts';
import { PLATFORM_TOKEN_ADDRESS } from '../../src/lib/protocol/chains.ts';
import {
	isPlatformToken,
	knownPlatformLaunch,
	missingPinnedChainIds,
	pinnedChainIds,
	pinPlatformToken,
	type ExploreFilters
} from '../../src/lib/protocol/explorePin.ts';

const MAINNET = [8453, 4663];
const SAFEST = PLATFORM_TOKEN_ADDRESS.toLowerCase();

function row(chainId: number, token: string, extra: Partial<LaunchRow> = {}): LaunchRow {
	return {
		...(knownPlatformLaunch(8453) as LaunchRow),
		chain_id: chainId,
		token,
		name: token.slice(0, 8),
		symbol: 'TKN',
		...extra
	};
}

const safestBase = row(8453, SAFEST, { symbol: 'SAFEST', volume_eth: '5' });
const safestRh = row(4663, SAFEST, { symbol: 'SAFEST', volume_eth: '0' });
const a = row(8453, '0x' + 'a1'.repeat(20), { volume_eth: '90' });
const b = row(8453, '0x' + 'b2'.repeat(20), { volume_eth: '1', graduated: true });
const c = row(4663, '0x' + 'c3'.repeat(20), { venue: 1 });
const v2 = row(8453, '0x' + 'd4'.repeat(20), { venue: 1 });

const all: ExploreFilters = { chainId: 'all', venue: 'all', graduated: 'all' };
const keys = (rows: LaunchRow[]) => rows.map((r) => r.chain_id + ':' + r.token.toLowerCase());
const pin = (rows: LaunchRow[], f: Partial<ExploreFilters> = {}, fetched: LaunchRow[] = [], chains = MAINNET) =>
	pinPlatformToken(rows, fetched, { ...all, ...f }, chains);

describe('pinnedChainIds', () => {
	it('pins both mainnet chains for All Chains', () => {
		assert.deepEqual(pinnedChainIds('all', MAINNET), [8453, 4663]);
	});
	it('pins only the selected chain', () => {
		assert.deepEqual(pinnedChainIds('8453', MAINNET), [8453]);
		assert.deepEqual(pinnedChainIds('4663', MAINNET), [4663]);
	});
	it('pins nothing on a chain without $SAFEST', () => {
		assert.deepEqual(pinnedChainIds('84532', [...MAINNET, 84532]), []);
	});
});

describe('pinPlatformToken ordering', () => {
	it('moves $SAFEST first under Recent sort', () => {
		const out = pin([a, safestBase, b], { chainId: '8453' });
		assert.deepEqual(keys(out), keys([safestBase, a, b]));
	});

	it('moves $SAFEST first under Volume sort even with the lowest volume', () => {
		const out = pin([a, b, safestBase], { chainId: '8453' });
		assert.equal(out[0].token, SAFEST);
		assert.deepEqual(keys(out.slice(1)), keys([a, b]));
	});

	it('pins one card per chain on All Chains, Base before Robinhood Chain', () => {
		const out = pin([c, safestRh, a, safestBase]);
		assert.deepEqual(keys(out), keys([safestBase, safestRh, c, a]));
	});

	it('pins the Robinhood Chain $SAFEST when that chain is selected', () => {
		const out = pin([c, safestRh], { chainId: '4663' });
		assert.deepEqual(keys(out), keys([safestRh, c]));
	});

	it('never duplicates $SAFEST, including mixed-case addresses', () => {
		const mixed = row(8453, PLATFORM_TOKEN_ADDRESS);
		const out = pin([a, safestBase, mixed], { chainId: '8453' });
		assert.equal(out.filter((r) => isPlatformToken(r.token)).length, 1);
	});

	it('uses the fetched row when the list omits $SAFEST', () => {
		const out = pin([a, b], { chainId: '8453' }, [safestBase]);
		assert.deepEqual(keys(out), keys([safestBase, a, b]));
	});

	it('prefers the list row over a fetched row', () => {
		const stale = { ...safestBase, volume_eth: '0' };
		const out = pin([safestBase, a], { chainId: '8453' }, [stale]);
		assert.equal(out[0].volume_eth, '5');
	});

	it('uses known deployment data as the last resort', () => {
		const known = knownPlatformLaunch(4663);
		assert.ok(known);
		const out = pin([c], { chainId: '4663' }, [known]);
		assert.equal(out[0].symbol, 'SAFEST');
		assert.equal(knownPlatformLaunch(84532), null);
	});

	it('reports which pinned chains are missing from the list', () => {
		assert.deepEqual(missingPinnedChainIds([safestBase, a], [8453, 4663]), [4663]);
		assert.deepEqual(missingPinnedChainIds([safestBase, safestRh], [8453, 4663]), []);
	});
});

describe('pinPlatformToken filters', () => {
	it('keeps $SAFEST first under the Uniswap V4 venue filter', () => {
		const out = pin([a, safestBase], { chainId: '8453', venue: '0' }, []);
		assert.equal(out[0].token, SAFEST);
	});

	it('keeps $SAFEST pinned first under the Uniswap V2 venue filter', () => {
		const out = pin([v2], { chainId: '8453', venue: '1' }, [safestBase]);
		assert.deepEqual(keys(out), keys([safestBase, v2]));
	});

	it('keeps $SAFEST first under the Bonding Curve stage filter', () => {
		const out = pin([a, safestBase], { chainId: '8453', graduated: 'curve' });
		assert.equal(out[0].token, SAFEST);
	});

	it('keeps $SAFEST pinned first under the Graduated filter while it is on the curve', () => {
		const out = pin([b], { chainId: '8453', graduated: 'graduated' }, [safestBase]);
		assert.deepEqual(keys(out), keys([safestBase, b]));
	});

	it('pins $SAFEST first under the Graduated filter once it has graduated', () => {
		const grad = { ...safestBase, graduated: true };
		const out = pin([b, grad], { chainId: '8453', graduated: 'graduated' });
		assert.deepEqual(keys(out), keys([grad, b]));
	});

	it('keeps both $SAFEST cards pinned on All Chains under venue and stage filters', () => {
		const out = pin([v2], { venue: '1', graduated: 'graduated' }, [safestBase, safestRh]);
		assert.deepEqual(keys(out), keys([safestBase, safestRh, v2]));
	});

	it('shows only the selected chain $SAFEST card under venue and stage filters', () => {
		const out = pin([], { chainId: '4663', venue: '1', graduated: 'graduated' }, [safestBase, safestRh]);
		assert.deepEqual(keys(out), keys([safestRh]));
		const base = pin([], { chainId: '8453', graduated: 'graduated' }, [safestBase, safestRh]);
		assert.deepEqual(keys(base), keys([safestBase]));
	});

	it('does not pin on Base Sepolia under any venue or stage filter', () => {
		const sep = row(84532, '0x' + 'e5'.repeat(20));
		const chains = [...MAINNET, 84532];
		for (const f of [{ venue: '1' }, { graduated: 'graduated' }, { venue: '0', graduated: 'curve' }]) {
			const out = pin([sep], { chainId: '84532', ...f }, [safestBase, safestRh], chains);
			assert.deepEqual(keys(out), keys([sep]));
		}
	});

	it('does not pin on Base Sepolia and leaves other rows alone', () => {
		const sep = row(84532, '0x' + 'e5'.repeat(20));
		const out = pin([sep], { chainId: 'all' }, [], [...MAINNET, 84532]);
		assert.deepEqual(keys(out), keys([sep]));
	});

	it('returns an empty list unchanged when nothing is pinned or listed', () => {
		assert.deepEqual(pin([], { chainId: '84532' }, [], [...MAINNET, 84532]), []);
	});
});
