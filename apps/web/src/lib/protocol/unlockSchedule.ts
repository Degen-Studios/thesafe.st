// apps/web/src/lib/protocol/unlockSchedule.ts
import { getLaunchTrades, type TradeRow } from '../api.ts';

import { ABIS } from './abis.ts';
import { formatToken, getPublicClient, parseBigIntSafe } from './chains.ts';
import { formatUnlockDate } from './disclosures.ts';

/** One lockup bucket covers a 24-hour window of merged buys. */
export const BUCKET_WINDOW_SECONDS = 86_400;

export interface RawUnlockBucket {
	startTs: number;
	lockupDuration: number;
	amountWei: bigint;
}

export interface UnlockScheduleSummary {
	unlockedNowWei: bigint;
	lockedRemainingWei: bigint;
	totalWei: bigint;
	nextUnlockTs: number | null;
	nextUnlockAmountWei: bigint;
	isRamping: boolean;
	headline: string;
	nextDateLabel: string | null;
	countdownLabel: string | null;
	source: 'onchain' | 'trades' | 'balance';
}

export interface UnlockTrackerInput {
	totalBalanceWei: bigint;
	sellableBalanceWei: bigint;
	buckets: readonly RawUnlockBucket[];
	tenureSeconds: number;
	nowSec: number;
	symbol: string;
	source: 'onchain' | 'trades' | 'balance';
}

/**
 * Gradual unlock ramp length matching LotLedgerLib: shrinks linearly from
 * lockupDuration at tenure=0 down to lockupDuration/2 once tenure reaches
 * twice the lockup duration, then stays flat.
 */
export function computeRampDurationSeconds(lockupDuration: number, tenureSeconds: number): number {
	if (!Number.isFinite(lockupDuration) || lockupDuration <= 0) return 0;
	const tenure = Number.isFinite(tenureSeconds) ? Math.max(0, tenureSeconds) : 0;
	const capped = Math.min(tenure, 2 * lockupDuration);
	return lockupDuration - capped / 4;
}

/**
 * Rebuilds lockup buckets from a wallet's buy trades: keeps only matching
 * buys, sorts them oldest first, then merges buys within 86,400 seconds of
 * the current bucket start into that bucket, moving its start to the latest
 * buy and summing amounts.
 */
export function buildBucketsFromBuyTrades(
	trades: readonly TradeRow[],
	wallet: string,
	lockupPeriodSeconds: number
): RawUnlockBucket[] {
	const walletLower = wallet.toLowerCase();
	const buys = trades
		.filter(
			(trade) => trade.side === 'buy' && trade.trader.toLowerCase() === walletLower
		)
		.slice()
		.sort((a, b) => a.block_timestamp - b.block_timestamp);

	const buckets: RawUnlockBucket[] = [];
	for (const trade of buys) {
		const amountWei = BigInt(trade.token_amount);
		const current = buckets[buckets.length - 1];
		if (current && trade.block_timestamp - current.startTs <= BUCKET_WINDOW_SECONDS) {
			current.startTs = trade.block_timestamp;
			current.amountWei += amountWei;
			continue;
		}
		buckets.push({
			startTs: trade.block_timestamp,
			lockupDuration: lockupPeriodSeconds,
			amountWei
		});
	}
	return buckets;
}

/** Plain-English countdown such as "6d 4h 12m 08s", "4h 05m 12s", "12m 05s", "45s", or "0s". */
export function formatCountdown(secondsRemaining: number): string {
	const total = Math.max(0, Math.floor(Number.isFinite(secondsRemaining) ? secondsRemaining : 0));
	const days = Math.floor(total / 86_400);
	const hours = Math.floor((total % 86_400) / 3_600);
	const minutes = Math.floor((total % 3_600) / 60);
	const seconds = total % 60;
	const pad = (n: number) => String(n).padStart(2, '0');
	if (days > 0) return `${days}d ${pad(hours)}h ${pad(minutes)}m ${pad(seconds)}s`;
	if (hours > 0) return `${hours}h ${pad(minutes)}m ${pad(seconds)}s`;
	if (minutes > 0) return `${minutes}m ${pad(seconds)}s`;
	return `${seconds}s`;
}

/**
 * Builds the unlock tracker summary for one wallet and token. unlockedNowWei
 * is the authoritative on-chain sellable amount; lockedRemainingWei is the
 * rest of the balance. The next unlock event prefers the earliest future hard
 * unlock start, then falls back to the earliest full-unlock (ramp) moment.
 */
export function computeUnlockTrackerSummary(input: UnlockTrackerInput): UnlockScheduleSummary {
	const unlockedNowWei = input.sellableBalanceWei;
	const totalWei = input.totalBalanceWei;
	const lockedRemainingWei = totalWei > unlockedNowWei ? totalWei - unlockedNowWei : 0n;

	let nextUnlockTs: number | null = null;
	let nextUnlockAmountWei = 0n;
	let isRamping = false;

	// First preference: the earliest bucket whose hard lockup has not ended yet.
	for (const bucket of input.buckets) {
		const unlockStartTs = bucket.startTs + bucket.lockupDuration;
		if (unlockStartTs > input.nowSec && (nextUnlockTs === null || unlockStartTs < nextUnlockTs)) {
			nextUnlockTs = unlockStartTs;
			nextUnlockAmountWei = bucket.amountWei;
			isRamping = false;
		}
	}
	// Buckets sharing that exact unlock start all release together, so sum them.
	if (nextUnlockTs !== null) {
		let combined = 0n;
		for (const bucket of input.buckets) {
			if (bucket.startTs + bucket.lockupDuration === nextUnlockTs) combined += bucket.amountWei;
		}
		nextUnlockAmountWei = combined;
	}

	// Second preference: every hard lockup ended, but some ramps are still running.
	if (nextUnlockTs === null) {
		let earliestFullUnlockTs: number | null = null;
		for (const bucket of input.buckets) {
			const ramp = computeRampDurationSeconds(bucket.lockupDuration, input.tenureSeconds);
			const fullUnlockTs = bucket.startTs + bucket.lockupDuration + ramp;
			if (fullUnlockTs > input.nowSec && (earliestFullUnlockTs === null || fullUnlockTs < earliestFullUnlockTs)) {
				earliestFullUnlockTs = fullUnlockTs;
			}
		}
		if (earliestFullUnlockTs !== null) {
			nextUnlockTs = earliestFullUnlockTs;
			nextUnlockAmountWei = lockedRemainingWei;
			isRamping = true;
		}
	}

	const nextDateLabel = nextUnlockTs === null ? null : formatUnlockDate(nextUnlockTs * 1000, 0);
	const countdownLabel =
		nextUnlockTs === null ? null : formatCountdown(Math.ceil(nextUnlockTs - input.nowSec));

	let headline: string;
	const unlockedLabel = formatToken(unlockedNowWei);
	const lockedLabel = formatToken(lockedRemainingWei);
	if (totalWei === 0n) {
		headline = `0 $${input.symbol} unlocked now (no $${input.symbol} in this wallet)`;
	} else if (lockedRemainingWei === 0n) {
		headline = `${unlockedLabel} $${input.symbol} unlocked now (all tokens ready to sell)`;
	} else if (nextUnlockTs !== null && nextDateLabel !== null && !isRamping) {
		const displayUnlockAmt =
			nextUnlockAmountWei > lockedRemainingWei ? lockedRemainingWei : nextUnlockAmountWei;
		headline = `${unlockedLabel} $${input.symbol} unlocked now, ${formatToken(displayUnlockAmt)} $${input.symbol} unlocks on ${nextDateLabel}`;
	} else if (nextUnlockTs !== null && nextDateLabel !== null && isRamping) {
		headline = `${unlockedLabel} $${input.symbol} unlocked now, ${lockedLabel} $${input.symbol} unlocks through ${nextDateLabel}`;
	} else {
		headline = `${unlockedLabel} $${input.symbol} unlocked now, ${lockedLabel} $${input.symbol} still locked`;
	}

	return {
		unlockedNowWei,
		lockedRemainingWei,
		totalWei,
		nextUnlockTs,
		nextUnlockAmountWei,
		isRamping,
		headline,
		nextDateLabel,
		countdownLabel,
		source: input.source
	};
}

/**
 * Reads a wallet's lockup buckets, preferring the on-chain LotLedger bucketAt
 * view (available on v1.1). When bucketAt is missing or reverts, as on v1
 * contracts, it falls back to rebuilding buckets from the wallet's buy trades.
 */
export async function readWalletUnlockBuckets(
	chainId: number,
	token: string,
	wallet: string,
	lockupPeriodSeconds: number,
	fallbackTrades?: readonly TradeRow[]
): Promise<{ buckets: RawUnlockBucket[]; source: 'onchain' | 'trades' }> {
	const client = getPublicClient(chainId);
	const contract = { address: token as `0x${string}`, abi: ABIS.safeSuperToken };

	const bucketCountOf = async (who: `0x${string}`): Promise<number> => {
		const result = await client.readContract({
			...contract,
			functionName: 'bucketCountOf',
			args: [who]
		});
		return Number(result);
	};

	try {
		const count = await bucketCountOf(wallet as `0x${string}`);
		const limit = Math.min(count, 32);
		const buckets: RawUnlockBucket[] = [];
		for (let i = 0; i < limit; i += 1) {
			const bucket = await client.readContract({
				...contract,
				functionName: 'bucketAt',
				args: [wallet as `0x${string}`, BigInt(i)]
			});
			// Solidity returns (uint48 startTs, uint32 lockupDuration, uint176 amount)
			// which viem decodes as a 3-element tuple [startTs, lockupDuration, amount].
			if (Array.isArray(bucket)) {
				buckets.push({
					startTs: Number(bucket[0] ?? 0),
					lockupDuration: Number(bucket[1] ?? 0),
					amountWei: parseBigIntSafe(bucket[2] ?? '0')
				});
			} else {
				const row = bucket as unknown as {
					startTs?: bigint | number | string;
					lockupDuration?: bigint | number | string;
					amount?: bigint | number | string;
					amountWei?: bigint | number | string;
				};
				buckets.push({
					startTs: Number(row.startTs ?? 0),
					lockupDuration: Number(row.lockupDuration ?? 0),
					amountWei: parseBigIntSafe(row.amount ?? row.amountWei ?? '0')
				});
			}
		}
		return { buckets, source: 'onchain' };
	} catch {
		// v1 contracts do not expose bucketAt: rebuild from indexed buy trades.
		const trades = fallbackTrades ?? (await getLaunchTrades(chainId, token, {
			trader: wallet,
			side: 'buy',
			limit: 200
		}));
		return { buckets: buildBucketsFromBuyTrades(trades, wallet, lockupPeriodSeconds), source: 'trades' };
	}
}

/**
 * EIP-191 signing message for unlock alert opt-in/out. The exact newline
 * layout must match the UnlockAlertsV1 verification in the API.
 */
export function unlockAlertSigningMessage(input: {
	action: 'opt_in' | 'opt_out';
	chainId: number;
	token: string;
	wallet: string;
	timestamp: number;
}): string {
	return [
		'TheSafe.st UnlockAlertsV1',
		`action: ${input.action}`,
		`chainId: ${input.chainId}`,
		`token: ${input.token.toLowerCase()}`,
		`wallet: ${input.wallet.toLowerCase()}`,
		`timestamp: ${input.timestamp}`
	].join('\n');
}