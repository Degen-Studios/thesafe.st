// apps/web/src/lib/protocol/tradePresets.ts
import { formatEther } from 'viem';

import type { MaxBuyResult } from './buyQuote.ts';
import { estimateCurveSell, PROTOCOL_CONSTANTS } from './chains.ts';

export const SELL_PRESET_PERCENTS = [25, 50, 75] as const;
export const BUY_PRESET_ETH = ['0.001', '0.005', '0.01'] as const;
export const IMPACT_MARGIN_BPS = 5; // stay just under the 3.00% cap

/** Token amount for a sell preset: the exact percentage of the sellable balance. */
export function sellPercentAmount(sellableWei: bigint, percent: number): bigint {
	if (sellableWei <= 0n) return 0n;
	return (sellableWei * BigInt(percent)) / 100n;
}

export interface MaxSafeSellParams {
	sellableWei: bigint;
	virtualEth: bigint;
	virtualToken: bigint;
	sellCreatorFeeBps: number;
}

/**
 * Largest token amount at or below sellableWei whose estimated sell price
 * impact stays within maxPriceImpactBps minus IMPACT_MARGIN_BPS. Impact grows
 * with the amount, so 0 always satisfies the bound; binary search over
 * [0, sellableWei] locates the boundary.
 */
export function maxSafeSell(p: MaxSafeSellParams): bigint {
	if (p.sellableWei <= 0n || p.virtualEth <= 0n || p.virtualToken <= 0n) return 0n;

	const impactBpsCap = PROTOCOL_CONSTANTS.maxPriceImpactBps - IMPACT_MARGIN_BPS;
	const withinBound = (amount: bigint): boolean =>
		estimateCurveSell(amount, p.virtualEth, p.virtualToken, p.sellCreatorFeeBps).priceImpactBps <=
		impactBpsCap;

	if (withinBound(p.sellableWei)) return p.sellableWei;

	// Largest feasible value in [0, sellableWei]; 0 is always feasible.
	let lo = 0n;
	let hi = p.sellableWei;
	while (lo + 1n < hi) {
		const mid = (lo + hi) / 2n;
		if (withinBound(mid)) {
			lo = mid;
		} else {
			hi = mid;
		}
	}
	return lo;
}

/** Full-precision ETH string for a token amount input field. */
export function formatTokenInput(wei: bigint): string {
	return formatEther(wei);
}

export const GAS_RESERVE_UNITS = 600_000n;
export const FALLBACK_GAS_RESERVE_WEI = 300_000_000_000_000n; // 0.0003 ETH

/** Gas reserve in wei: 600k gas units at the given price, or a fixed fallback. */
export function gasReserveWei(gasPriceWei: bigint | null): bigint {
	return gasPriceWei !== null && gasPriceWei > 0n
		? gasPriceWei * GAS_RESERVE_UNITS
		: FALLBACK_GAS_RESERVE_WEI;
}

/**
 * Caps a buy quote by the wallet's spendable ETH after the gas reserve.
 * Callers only use ethIn from the result, so the capped copy zeroes tokensOut.
 * Returns the quote unchanged when there is no wallet or the balance covers it.
 */
export function capBuyByEthBalance(
	result: MaxBuyResult,
	ethBalanceWei: bigint | null,
	gasPriceWei: bigint | null
): MaxBuyResult {
	if (ethBalanceWei === null) return result;
	const reserve = gasReserveWei(gasPriceWei);
	const spendable = ethBalanceWei > reserve ? ethBalanceWei - reserve : 0n;
	if (result.ethIn <= spendable) return result;
	return {
		...result,
		ethIn: spendable,
		tokensOut: 0n,
		limitedBy: 'balance',
		hints: [...result.hints, 'Limited by your ETH balance after a gas reserve.']
	};
}