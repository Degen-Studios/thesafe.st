// apps/web/src/lib/protocol/bundlingCheck.ts
import type { TradeRow } from '../api.ts';
import { PROTOCOL_CONSTANTS, parseBigIntSafe } from './chains.ts';

/**
 * Informational bundling detection for token pages.
 *
 * Flags a possible coordinated buying pattern: at least BUNDLING_MIN_WALLETS
 * distinct wallets, each buying at or above the near-cap supply share inside
 * a single BUNDLING_WINDOW_SECONDS window. This is a read-only heads-up for
 * traders. It never blocks, delays, or changes any trade.
 */

/** Minimum number of distinct wallets in one window to flag a cluster. */
export const BUNDLING_MIN_WALLETS = 3;

/** Sliding-window length in seconds for clustering buys. */
export const BUNDLING_WINDOW_SECONDS = 300;

/**
 * A wallet counts toward a cluster when its combined buys inside one window
 * reach this share of total supply: 20 bps (0.20%), which is 80% of the 0.25%
 * opening per-buy cap. Splitting a buy across several trades does not dodge
 * the check because wallet totals are aggregated first.
 */
export const BUNDLING_NEAR_CAP_BPS = 20;

export interface BundledWallet {
	/** Lowercased trader address from the indexed trade row. */
	readonly address: string;
	/** Tokens bought by this wallet inside the flagged window. */
	readonly tokensBought: bigint;
	/** tokensBought as basis points of total supply. */
	readonly supplyBps: number;
	/** Number of qualifying buys by this wallet inside the window. */
	readonly buyCount: number;
}

export interface BundlingResult {
	/** True when a coordinated cluster was detected. */
	readonly flagged: boolean;
	/** Distinct wallets inside the strongest flagged window. */
	readonly walletCount: number;
	/** Tokens bought by the whole cluster. */
	readonly combinedTokens: bigint;
	/** combinedTokens as basis points of total supply. */
	readonly combinedSupplyBps: number;
	/** Width of the flagged window in seconds. */
	readonly spanSeconds: number;
	/** Flagged wallets, sorted by tokensBought desc then address asc. */
	readonly wallets: readonly BundledWallet[];
}

interface ValidBuy {
	readonly trader: string;
	readonly amountWei: bigint;
	readonly timestamp: number;
}

interface WalletAggregate {
	tokens: bigint;
	count: number;
	minTs: number;
	maxTs: number;
}

interface ClusterAggregation {
	readonly walletCount: number;
	readonly combinedTokens: bigint;
	readonly spanSeconds: number;
	/** Freshly built per window; never shared with any other window. */
	readonly wallets: BundledWallet[];
}

const EMPTY_RESULT: BundlingResult = {
	flagged: false,
	walletCount: 0,
	combinedTokens: 0n,
	combinedSupplyBps: 0,
	spanSeconds: 0,
	wallets: []
};

function toBps(amountWei: bigint, totalSupplyWei: bigint): number {
	return Number((amountWei * 10_000n) / totalSupplyWei);
}

/** Keeps only buys that could be part of a coordinated cluster, sorted by time. */
function validBuys(trades: readonly TradeRow[]): ValidBuy[] {
	const buys: ValidBuy[] = [];
	for (const trade of trades) {
		if (trade.side !== 'buy') continue;
		const trader = (trade.trader ?? '').trim().toLowerCase();
		if (!trader) continue;
		const amountWei = parseBigIntSafe(trade.token_amount);
		if (amountWei <= 0n) continue;
		const timestamp = trade.block_timestamp;
		if (!Number.isFinite(timestamp) || timestamp <= 0) continue;
		buys.push({ trader, amountWei, timestamp });
	}
	return buys.sort((a, b) => a.timestamp - b.timestamp);
}

/** Aggregates one window starting at buys[start]; null when it does not qualify. */
function evaluateWindow(
	buys: readonly ValidBuy[],
	start: number,
	totalSupplyWei: bigint,
	nearCapWei: bigint
): ClusterAggregation | null {
	const windowEnd = buys[start].timestamp + BUNDLING_WINDOW_SECONDS;
	const totals = new Map<string, WalletAggregate>();
	for (let j = start; j < buys.length && buys[j].timestamp <= windowEnd; j += 1) {
		const buy = buys[j];
		const existing = totals.get(buy.trader);
		if (existing) {
			existing.tokens += buy.amountWei;
			existing.count += 1;
			existing.maxTs = buy.timestamp;
		} else {
			totals.set(buy.trader, {
				tokens: buy.amountWei,
				count: 1,
				minTs: buy.timestamp,
				maxTs: buy.timestamp
			});
		}
	}

	let qualifying = 0;
	let combinedTokens = 0n;
	let minTs = Number.POSITIVE_INFINITY;
	let maxTs = 0;
	const wallets: BundledWallet[] = [];
	for (const [address, agg] of totals.entries()) {
		if (agg.tokens < nearCapWei) continue;
		qualifying += 1;
		combinedTokens += agg.tokens;
		if (agg.minTs < minTs) minTs = agg.minTs;
		if (agg.maxTs > maxTs) maxTs = agg.maxTs;
		wallets.push({
			address,
			tokensBought: agg.tokens,
			supplyBps: toBps(agg.tokens, totalSupplyWei),
			buyCount: agg.count
		});
	}
	if (qualifying < BUNDLING_MIN_WALLETS) return null;

	wallets.sort((a, b) => {
		if (b.tokensBought !== a.tokensBought) return b.tokensBought > a.tokensBought ? 1 : -1;
		return a.address < b.address ? -1 : a.address > b.address ? 1 : 0;
	});

	return {
		walletCount: wallets.length,
		combinedTokens,
		spanSeconds: maxTs - minTs,
		wallets
	};
}

/** Strongest cluster wins: most wallets, then most tokens, then tightest span. */
function isStronger(candidate: ClusterAggregation, best: ClusterAggregation | null): boolean {
	if (best === null) return true;
	if (candidate.walletCount !== best.walletCount) return candidate.walletCount > best.walletCount;
	if (candidate.combinedTokens !== best.combinedTokens) {
		return candidate.combinedTokens > best.combinedTokens;
	}
	return candidate.spanSeconds < best.spanSeconds;
}

/**
 * Scans indexed trades for a coordinated buying cluster. Returns an unflagged
 * result for empty input or a non-positive total supply.
 */
export function detectBundledBuys(
	trades: readonly TradeRow[],
	totalSupplyWei: bigint = PROTOCOL_CONSTANTS.totalSupply
): BundlingResult {
	if (totalSupplyWei <= 0n) return EMPTY_RESULT;
	const nearCapWei = (totalSupplyWei * BigInt(BUNDLING_NEAR_CAP_BPS)) / 10_000n;
	const buys = validBuys(trades);

	let best: ClusterAggregation | null = null;
	for (let i = 0; i < buys.length; i += 1) {
		const candidate = evaluateWindow(buys, i, totalSupplyWei, nearCapWei);
		if (candidate === null) continue;
		if (isStronger(candidate, best)) best = candidate;
	}

	if (best === null) return EMPTY_RESULT;

	return {
		flagged: true,
		walletCount: best.walletCount,
		combinedTokens: best.combinedTokens,
		combinedSupplyBps: toBps(best.combinedTokens, totalSupplyWei),
		spanSeconds: best.spanSeconds,
		wallets: best.wallets.map((wallet) => ({ ...wallet }))
	};
}

/** Human-readable window length: "under 1 minute", "1 minute", or a minute count. */
export function formatBundlingSpan(spanSeconds: number): string {
	if (!Number.isFinite(spanSeconds) || spanSeconds < 60) return 'under 1 minute';
	const mins = Math.max(1, Math.round(spanSeconds / 60));
	return mins === 1 ? '1 minute' : `${mins} minutes`;
}