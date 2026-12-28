// apps/web/tests/unit/explore-pin.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import type { LaunchRow } from '../../src/lib/api.ts';
import { PLATFORM_TOKEN_ADDRESS } from '../../src/lib/protocol/chains.ts';
import {
	isPlatformToken,
	isSellOnlyToken,
	knownPlatformLaunch,
	missingPinnedChainIds,
	pinnedChainIds,
	pinPlatformToken,
	PLATFORM_TOKEN_DELISTED,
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

describe('delisted $SAFEST platform token policy', () => {
	it('marks $SAFEST as delisted and sell-only while leaving other tokens unaffected', () => {
		assert.equal(PLATFORM_TOKEN_DELISTED, true);
		assert.equal(isPlatformToken(SAFEST), true);
		assert.equal(isPlatformToken(PLATFORM_TOKEN_ADDRESS), true);
		assert.equal(isSellOnlyToken(SAFEST), true);
		assert.equal(isSellOnlyToken(PLATFORM_TOKEN_ADDRESS), true);
		assert.equal(isSellOnlyToken(a.token), false);
		assert.equal(isSellOnlyToken(null), false);
	});

	it('pins nothing on any chain filter while delisted', () => {
		assert.deepEqual(pinnedChainIds('all', MAINNET), []);
		assert.deepEqual(pinnedChainIds('8453', MAINNET), []);
		assert.deepEqual(pinnedChainIds('4663', MAINNET), []);
		assert.deepEqual(pinnedChainIds('84532', [...MAINNET, 84532]), []);
	});

	it('strips $SAFEST from explore rows regardless of case, sort, or fetched fallback', () => {
		const mixed = row(8453, PLATFORM_TOKEN_ADDRESS);
		assert.deepEqual(keys(pin([a, safestBase, b, mixed], { chainId: '8453' }, [safestBase])), keys([a, b]));
		assert.deepEqual(keys(pin([c, safestRh, a, safestBase], {}, [safestBase, safestRh])), keys([c, a]));
		assert.deepEqual(keys(pin([v2], { chainId: '8453', venue: '1' }, [safestBase])), keys([v2]));
		assert.deepEqual(keys(pin([b], { chainId: '8453', graduated: 'graduated' }, [safestBase])), keys([b]));
		assert.deepEqual(keys(pin([], { chainId: '8453' }, [safestBase])), []);
	});

	it('reports missing pinned chains cleanly and retains known launch metadata helper', () => {
		assert.deepEqual(missingPinnedChainIds([safestBase, a], []), []);
		assert.deepEqual(missingPinnedChainIds([safestBase, a], [8453, 4663]), [4663]);
		const known = knownPlatformLaunch(4663);
		assert.ok(known);
		assert.equal(known.symbol, 'SAFEST');
		assert.equal(knownPlatformLaunch(84532), null);
	});
});
