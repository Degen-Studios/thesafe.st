// apps/web/src/lib/protocol/explorePin.ts
import type { LaunchRow } from '../api.ts';
import {
	PLATFORM_TOKEN_ADDRESS,
	PLATFORM_TOKEN_CHAIN_IDS,
	PLATFORM_TOKEN_DEPLOYMENTS
} from './chains.ts';

export const PLATFORM_TOKEN_LABEL = 'Launchpad token';
/** When true, $SAFEST is hidden from discovery/promo UI and direct token pages open in Sell-Only mode. */
export const PLATFORM_TOKEN_DELISTED = true;

export interface ExploreFilters {
	chainId: string;
	venue: string;
	graduated: string;
}

export function isPlatformToken(token: string | null | undefined): boolean {
	if (!token) return false;
	return token.toLowerCase() === PLATFORM_TOKEN_ADDRESS.toLowerCase();
}

export function isSellOnlyToken(token: string | null | undefined): boolean {
	return PLATFORM_TOKEN_DELISTED && isPlatformToken(token);
}

/** Chains whose $SAFEST card is pinned for the current chain filter. */
export function pinnedChainIds(filterChainId: string, selectableChainIds: readonly number[]): number[] {
	if (PLATFORM_TOKEN_DELISTED) return [];
	const hosts = PLATFORM_TOKEN_CHAIN_IDS.filter((id) => selectableChainIds.includes(id));
	if (filterChainId === 'all') return [...hosts];
	const selected = Number(filterChainId);
	return hosts.filter((id) => id === selected);
}

/** Pinned chains whose $SAFEST row is missing from the list and must be fetched. */
export function missingPinnedChainIds(rows: readonly LaunchRow[], chainIds: readonly number[]): number[] {
	return chainIds.filter(
		(id) => !rows.some((row) => row.chain_id === id && isPlatformToken(row.token))
	);
}

/**
 * Returns the list with one $SAFEST card per pinned chain first (Base before
 * Robinhood Chain), followed by the remaining rows in their existing order.
 * The pinned card stays first under every venue and stage filter, because
 * $SAFEST is pinned permanently; the neutral label sets it apart. Only the
 * chain filter decides which pinned cards appear. Any other $SAFEST
 * row is dropped from the body so it is never duplicated.
 */
export function pinPlatformToken(
	rows: readonly LaunchRow[],
	fetched: readonly LaunchRow[],
	filters: ExploreFilters,
	selectableChainIds: readonly number[]
): LaunchRow[] {
	if (PLATFORM_TOKEN_DELISTED) {
		return rows.filter((row) => !isPlatformToken(row.token));
	}
	const chainIds = pinnedChainIds(filters.chainId, selectableChainIds);
	const pinned: LaunchRow[] = [];
	for (const id of chainIds) {
		const row =
			rows.find((r) => r.chain_id === id && isPlatformToken(r.token)) ??
			fetched.find((r) => r.chain_id === id && isPlatformToken(r.token));
		if (!row) continue;
		pinned.push(row);
	}
	const pinnedChains = new Set(chainIds);
	const rest = rows.filter(
		(row) => !(isPlatformToken(row.token) && pinnedChains.has(row.chain_id))
	);
	return [...pinned, ...rest];
}

/**
 * Last-resort $SAFEST card built from known deployment data, used only when
 * both the list and the detail request fail. Live figures are unknown then,
 * so they are zero and the card still links to the token page.
 */
export function knownPlatformLaunch(chainId: number): LaunchRow | null {
	const known = PLATFORM_TOKEN_DEPLOYMENTS[chainId];
	if (!known) return null;
	return {
		chain_id: chainId,
		launch_id: known.launchId,
		token: PLATFORM_TOKEN_ADDRESS,
		name: 'TheSafest',
		symbol: 'SAFEST',
		curve: known.curve,
		lp_adapter: known.lpAdapter,
		fdc: known.fdc,
		treasury: known.treasury,
		boost_vault: known.boostVault,
		governor: known.governor,
		deployer: known.deployer,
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
		deployed_timestamp: known.deployedTimestamp
	};
}
