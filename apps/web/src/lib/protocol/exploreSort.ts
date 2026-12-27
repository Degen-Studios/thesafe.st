// apps/web/src/lib/protocol/exploreSort.ts
import type { LaunchRow } from '../api.ts';
import { CURVE_PRESETS, parseBigIntSafe, PROTOCOL_CONSTANTS } from './chains.ts';

export type ExploreSort = 'recent' | 'volume' | 'marketcap';

const WEI = 10n ** 18n;

/** Initial virtual ETH reserve of a launch's curve preset, in wei. Defaults to the standard preset. */
function presetVirtualEthWei(preset: number): bigint {
	const entry =
		CURVE_PRESETS.find((c) => c.preset === preset) ??
		CURVE_PRESETS.find((c) => c.preset === 1) ??
		CURVE_PRESETS[0];
	// Preset values carry at most six decimals, so scale through micro-ETH to
	// avoid float rounding when converting to wei.
	const microEth = BigInt(Math.round(entry.virtualEth * 1_000_000));
	return (microEth * WEI) / 1_000_000n;
}

/**
 * Implied market cap of the curve in wei: spot price times total supply, where
 * the constant-product price is P(e) = (v0 + e)^2 / (v0 * y0) with
 * y0 = totalSupply * 25/24 and e = eth_raised. Returns 0n when the preset has
 * no positive virtual ETH reserve.
 */
export function curveMarketCapWei(row: Pick<LaunchRow, 'preset' | 'eth_raised'>): bigint {
	const v0 = presetVirtualEthWei(row.preset);
	if (v0 <= 0n) return 0n;
	const totalSupply = PROTOCOL_CONSTANTS.totalSupply;
	const y0 = (totalSupply * 25n) / 24n;
	const vEth = v0 + parseBigIntSafe(row.eth_raised);
	return (vEth * vEth * totalSupply) / (v0 * y0);
}

/**
 * New array sorted by the requested key, each descending. Ties break by
 * deployed_block descending so equal rows keep a stable newest-block-first order.
 */
export function sortLaunches(rows: readonly LaunchRow[], sort: ExploreSort): LaunchRow[] {
	const out = [...rows];
	const newerBlockFirst = (a: LaunchRow, b: LaunchRow): number => b.deployed_block - a.deployed_block;
	switch (sort) {
		case 'volume':
			out.sort((a, b) => {
				const av = parseBigIntSafe(a.volume_eth);
				const bv = parseBigIntSafe(b.volume_eth);
				if (av !== bv) return av > bv ? -1 : 1;
				return newerBlockFirst(a, b);
			});
			break;
		case 'marketcap':
			out.sort((a, b) => {
				const am = curveMarketCapWei(a);
				const bm = curveMarketCapWei(b);
				if (am !== bm) return am > bm ? -1 : 1;
				return newerBlockFirst(a, b);
			});
			break;
		case 'recent':
		default:
			out.sort((a, b) => {
				if (a.deployed_timestamp !== b.deployed_timestamp) {
					return b.deployed_timestamp - a.deployed_timestamp;
				}
				return newerBlockFirst(a, b);
			});
			break;
	}
	return out;
}