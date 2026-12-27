// apps/web/src/lib/protocol/tradePresetActions.ts
import type { Address } from 'viem';

import type { MaxBuyResult } from './buyQuote.ts';
import { getPublicClient } from './chains.ts';
import { readLiveMaxBuy } from './maxBuyLive.ts';
import {
	BUY_PRESET_ETH,
	capBuyByEthBalance,
	maxSafeSell,
	SELL_PRESET_PERCENTS,
	sellPercentAmount,
	type MaxSafeSellParams
} from './tradePresets.ts';

/** A single preset chip rendered by TradePresets.svelte. */
export interface PresetButton {
	label: string;
	testid: string;
	disabled?: boolean;
	title?: string;
}

/** Curve and wallet context shared by the sell and buy max-safe readers. */
export interface MaxSafeContext {
	chainId: number;
	token: string;
	curve: string;
	account: Address;
	creatorFeeBps: number;
	isGraduated: boolean;
	virtualEth: bigint;
	virtualToken: bigint;
}

/**
 * Sell preset buttons: 25/50/75 percent of the sellable balance plus a Max safe
 * entry. The percent buttons are disabled only when nothing is sellable; this
 * never touches the Sell submit button.
 */
export function buildSellPresetButtons(sellableWei: bigint): PresetButton[] {
	const disabled = sellableWei <= 0n;
	const title = disabled ? 'Nothing is sellable right now.' : 'Fills the sell amount only.';
	return [
		...SELL_PRESET_PERCENTS.map((pct) => ({
			label: `${pct}%`,
			testid: `sell-preset-${pct}`,
			disabled,
			title
		})),
		{
			label: 'Max safe',
			testid: 'sell-preset-max',
			disabled,
			title: 'Largest sell that keeps price impact under the cap. Fills the amount only.'
		}
	];
}

/** Sell preset fills: percent of sellable, or the impact-capped maximum. */
export function resolveSellPreset(
	testid: string,
	sellableWei: bigint,
	params: MaxSafeSellParams
): bigint | null {
	if (testid === 'sell-preset-max') return maxSafeSell(params);
	const match = /^sell-preset-(\d+)$/.exec(testid);
	if (!match) return null;
	return sellPercentAmount(sellableWei, Number(match[1]));
}

/** Buy preset chips: fixed ETH quick amounts plus Max safe. */
export function buildBuyPresetButtons(opts: {
	maxDisabled: boolean;
	maxDisabledReason: string | null;
}): PresetButton[] {
	return [
		...BUY_PRESET_ETH.map((eth) => ({
			label: `${eth} ETH`,
			testid: `buy-preset-${eth}`,
			title: `Fills ${eth} ETH into the buy amount. Fills the amount only.`
		})),
		{
			label: 'Max safe',
			testid: 'buy-preset-max',
			disabled: opts.maxDisabled,
			title: opts.maxDisabledReason ?? 'Largest safe buy. Fills the amount only.'
		}
	];
}

/** Quick-amount presets spend a fixed ETH value; returns null for other testids. */
export function resolveBuyPresetEth(testid: string): string | null {
	const match = /^buy-preset-(\d+(?:\.\d+)?)$/.exec(testid);
	if (!match) return null;
	return BUY_PRESET_ETH.includes(match[1] as (typeof BUY_PRESET_ETH)[number]) ? match[1] : null;
}

/**
 * Largest buy within live caps, additionally capped by the wallet's ETH balance
 * after a gas reserve. Balance or gas price read failures degrade to null so
 * the cap simply does not apply.
 */
export async function readMaxSafeBuy(ctx: MaxSafeContext): Promise<MaxBuyResult> {
	const result = await readLiveMaxBuy({
		chainId: ctx.chainId,
		token: ctx.token as Address,
		curve: ctx.curve as Address,
		account: ctx.account,
		creatorFeeBps: ctx.creatorFeeBps,
		isGraduated: ctx.isGraduated,
		fallbackVirtualEth: ctx.virtualEth,
		fallbackVirtualToken: ctx.virtualToken
	});
	const client = getPublicClient(ctx.chainId);
	const [balanceRes, gasRes] = await Promise.allSettled([
		client.getBalance({ address: ctx.account }),
		client.getGasPrice()
	]);
	const balance = balanceRes.status === 'fulfilled' ? balanceRes.value : null;
	const gasPrice = gasRes.status === 'fulfilled' ? gasRes.value : null;
	return capBuyByEthBalance(result, balance, gasPrice);
}