// apps/web/src/lib/protocol/buyQuote.ts
import { estimateCurveBuy, PROTOCOL_CONSTANTS } from './chains.ts';

const BPS_DEN = PROTOCOL_CONSTANTS.bpsDenominator;

/**
 * Smallest gross ETH input whose curve quote yields at least targetNetTokens
 * net tokens. Returns 0n when the target is not positive. Binary search over
 * a geometrically grown upper bound, since output grows with input.
 */
export function ethInForNetTokens(
	targetNetTokens: bigint,
	virtualEth: bigint,
	virtualToken: bigint,
	creatorFeeBps: number
): bigint {
	if (targetNetTokens <= 0n) return 0n;

	// Grow an upper bound until the quote clears the target.
	let hi = targetNetTokens < 1n ? 1n : targetNetTokens;
	let guard = 0n;
	while (estimateCurveBuy(hi, virtualEth, virtualToken, creatorFeeBps).outputWei < targetNetTokens) {
		hi *= 2n;
		guard += 1n;
		if (guard > 200n) return hi; // Pathological curve; bail with the bound.
	}

	let lo = 0n;
	while (lo < hi) {
		const mid = (lo + hi) / 2n;
		if (estimateCurveBuy(mid, virtualEth, virtualToken, creatorFeeBps).outputWei >= targetNetTokens) {
			hi = mid;
		} else {
			lo = mid + 1n;
		}
	}
	return lo;
}

/**
 * Largest gross ETH input whose estimated price impact stays within
 * maxImpactBps. Uses vEth * 10 as the geometric upper bound.
 */
export function maxEthForImpact(
	virtualEth: bigint,
	virtualToken: bigint,
	creatorFeeBps: number,
	maxImpactBps: number
): bigint {
	const hi = virtualEth * 10n;
	if (hi <= 0n) return 0n;
	if (
		estimateCurveBuy(hi, virtualEth, virtualToken, creatorFeeBps).priceImpactBps <= maxImpactBps
	) {
		return hi;
	}

	// Largest feasible value in [0, hi]; 0 is always feasible.
	let lo = 0n;
	let upper = hi;
	while (lo + 1n < upper) {
		const mid = (lo + upper) / 2n;
		if (estimateCurveBuy(mid, virtualEth, virtualToken, creatorFeeBps).priceImpactBps <= maxImpactBps) {
			lo = mid;
		} else {
			upper = mid;
		}
	}
	return lo;
}

export interface MaxBuyParams {
	virtualEth: bigint;
	virtualToken: bigint;
	creatorFeeBps: number;
	walletBalance: bigint;
	totalSupply: bigint;
	inOpeningPhase: boolean;
	openingPerBlockCapBps: number;
	blockBuyVolumeThisBlock: bigint;
	walletBoughtThisBlock: boolean;
	ethRaised: bigint;
	graduationTarget: bigint;
	marginBps?: number;
}

export interface MaxBuyResult {
	ethIn: bigint;
	tokensOut: bigint;
	limitedBy: 'wallet_cap' | 'tx_cap' | 'block_cap' | 'impact_cap' | 'graduation' | 'one_buy_per_block' | 'balance' | 'none';
	atCap: boolean;
	hints: string[];
}

function capTokensBps(totalSupply: bigint, bps: bigint): bigint {
	return (totalSupply * bps) / BPS_DEN;
}

/**
 * Computes the largest safe buy for the current curve, wallet, and phase.
 *
 * Caps are expressed in bps of totalSupply and applied through the remaining
 * allowance: wallet cap (50 bps opening / 100 bps after), tx cap (25 bps
 * opening only), and per-block cap (opening only). A default 1% safety margin
 * is shaved off the remaining allowance, then the impact cap (295 bps, just
 * under the 3.00% protocol limit) and the graduation ETH ceiling are applied
 * in turn.
 */
export function computeMaxBuy(p: MaxBuyParams): MaxBuyResult {
	const marginBps = p.marginBps ?? 100;
	const hints: string[] = [];

	if (p.inOpeningPhase && p.walletBoughtThisBlock) {
		return {
			ethIn: 0n,
			tokensOut: 0n,
			limitedBy: 'one_buy_per_block',
			atCap: false,
			hints: ['Opening phase allows one buy per block per wallet. Try again next block.']
		};
	}

	const walletCapBps = p.inOpeningPhase
		? BigInt(PROTOCOL_CONSTANTS.openingMaxWalletBps)
		: 100n;
	const txCapBps = p.inOpeningPhase ? BigInt(PROTOCOL_CONSTANTS.openingMaxTxBps) : null;
	const blockCapBps = p.inOpeningPhase ? BigInt(p.openingPerBlockCapBps) : null;

	const walletCapTokens = capTokensBps(p.totalSupply, walletCapBps);
	let allowed = p.walletBalance >= walletCapTokens ? 0n : walletCapTokens - p.walletBalance;
	let bindingCap: 'wallet_cap' | 'tx_cap' | 'block_cap' = 'wallet_cap';
	let limitedBy: MaxBuyResult['limitedBy'] = 'none';

	if (txCapBps !== null) {
		const txCapTokens = capTokensBps(p.totalSupply, txCapBps);
		if (txCapTokens < allowed) {
			allowed = txCapTokens;
			bindingCap = 'tx_cap';
		}
	}
	if (blockCapBps !== null) {
		const blockCapTokens = capTokensBps(p.totalSupply, blockCapBps);
		const blockRemaining =
			p.blockBuyVolumeThisBlock >= blockCapTokens
				? 0n
				: blockCapTokens - p.blockBuyVolumeThisBlock;
		if (blockRemaining < allowed) {
			allowed = blockRemaining;
			bindingCap = 'block_cap';
		}
	}

	if (allowed <= 0n) {
		return {
			ethIn: 0n,
			tokensOut: 0n,
			limitedBy: bindingCap,
			atCap: true,
			hints: ['You are at your buy limit for the current phase.']
		};
	}

	// Safety margin under the remaining allowance.
	if (marginBps > 0n) {
		allowed = (allowed * (BPS_DEN - BigInt(marginBps))) / BPS_DEN;
		const pct = (Number(marginBps) / 100).toFixed(2).replace(/\.?0+$/, '');
		hints.push(`Includes a ${pct}% safety margin under your wallet cap.`);
	}

	let ethIn = ethInForNetTokens(allowed, p.virtualEth, p.virtualToken, p.creatorFeeBps);

	// Impact cap: stay just under the 3.00% protocol limit.
	const impactBpsCap = PROTOCOL_CONSTANTS.maxPriceImpactBps - 5;
	const ethImpactCap = maxEthForImpact(
		p.virtualEth,
		p.virtualToken,
		p.creatorFeeBps,
		impactBpsCap
	);
	if (ethIn > ethImpactCap) {
		ethIn = ethImpactCap;
		limitedBy = 'impact_cap';
		hints.push('Capped by the 3.00% price impact limit.');
	}

	// Graduation: net ETH into the curve cannot exceed the remaining target.
	const remainingNet = p.graduationTarget > p.ethRaised ? p.graduationTarget - p.ethRaised : 0n;
	const totalFeeBps =
		PROTOCOL_CONSTANTS.platformFeeBps +
		PROTOCOL_CONSTANTS.liquidityFeeBps +
		PROTOCOL_CONSTANTS.holderBoostFeeBps +
		BigInt(p.creatorFeeBps);
	const grossMax =
		totalFeeBps < BPS_DEN ? (remainingNet * BPS_DEN) / (BPS_DEN - totalFeeBps) : 0n;
	if (ethIn > grossMax) {
		ethIn = grossMax;
		limitedBy = 'graduation';
		hints.push('Capped by the remaining ETH needed for graduation.');
	}

	const tokensOut = estimateCurveBuy(ethIn, p.virtualEth, p.virtualToken, p.creatorFeeBps).outputWei;
	return { ethIn, tokensOut, limitedBy, atCap: false, hints };
}