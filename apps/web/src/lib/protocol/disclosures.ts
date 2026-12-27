// apps/web/src/lib/protocol/disclosures.ts

/** Title shared by every TLDR panel instance across the app. */
export const TLDR_TITLE = 'TLDR: how a SafeSuperToken works';

export interface TldrBullet {
	readonly text: string;
	readonly detail: string;
}

const SECONDS_PER_DAY = 86_400;

/**
 * The nine protocol TLDR bullets in display order. When lockupDays is a finite
 * number, the lockup and gradual unlock bullets substitute the actual lockup
 * length for the generic "this token's lockup period" wording. All other
 * bullets are fixed.
 */
export function tldrBullets(lockupDays: number | null): TldrBullet[] {
	const hasDays = typeof lockupDays === 'number' && Number.isFinite(lockupDays);
	const lockupPhrase = hasDays ? `${lockupDays} days` : "this token's lockup period (3 to 14 days, chosen by the launcher)";
	const rampRange = hasDays
		? (formatUnlockRampRange(lockupDays * SECONDS_PER_DAY) ?? 'half to the full lockup period')
		: 'half to the full lockup period';

	return [
		{
			text: `Every buy is locked for ${lockupPhrase}. You can't sell those tokens until the lockup ends.`,
			detail:
				'This is a hard lock: tokens you buy cannot be sold during the lockup period. After it ends they unlock gradually on a linear ramp lasting between half and the full lockup period, depending on how long you held them.'
		},
		{
			text: `Unlocking is gradual. When a buy's lockup ends, its tokens unlock steadily over the next ${rampRange}, so nothing unlocks all at once. Longer-term holders get the shorter end.`,
			detail:
				"Tokens unlock at a steady rate from start to finish. The unlock takes the full lockup period for a new holder and shrinks as you hold longer, down to half the lockup once you've held for twice the lockup period. Once tokens unlock they stay sellable, with no relock."
		},
		{
			text: 'Buys made on the same day share one timer, which counts from your latest buy that day.',
			detail:
				'Buys made within the same 24-hour window are merged into one shared timer, and that timer follows the latest buy in the window. A later buy in the same window can extend the lock for the earlier ones.'
		},
		{
			text: 'Buying is never paused or closed.',
			detail:
				'The contracts contain no pause or close function for buying. Your ability to buy never depends on an admin decision.'
		},
		{
			text: 'No wallet can hold more than 1% of supply. For the first 15 minutes: 0.5% per wallet, 0.25% per buy.',
			detail:
				'The whale wall permanently caps any wallet at 1% of total supply. During the first 15 minutes after launch, each wallet is capped at 0.5% and each single buy at 0.25%.'
		},
		{
			text: "A single trade can't move the price more than 3%. Trades over a limit fail and cost only gas.",
			detail:
				'The bonding curve enforces a hard 3% maximum price impact per trade. A trade that would move the price further reverts on-chain and costs only gas.'
		},
		{
			text: 'Fees are set at launch and can never be changed.',
			detail:
				'Creator fees are written into the contracts at launch and range from 0% to 2% on each side. Nobody can change them later.'
		},
		{
			text: "After graduation, liquidity is sealed permanently and can't be pulled.",
			detail:
				'On Uniswap V4 the LP position is held by an adapter contract that has no withdraw function. On Uniswap V2 the LP tokens are permanently burned, so liquidity can never be pulled.'
		},
		{
			text: 'Rug-resistant by verifiable on-chain design, not risk-free.',
			detail:
				'Verifiable on-chain design removes the common rug vectors, but market risk and undiscovered smart contract risk remain. Verifiable does not mean risk-free.'
		}
	];
}

/** Converts an on-chain lockup period in seconds to whole days, rounding to the nearest day. */
export function lockupDaysFromSeconds(seconds: number): number {
	if (!Number.isFinite(seconds) || seconds <= 0) return 0;
	return Math.round(seconds / SECONDS_PER_DAY);
}

/**
 * Formats a non-negative duration number, keeping ".5" style fractions and
 * dropping a trailing ".0". Example: 3.5 -> "3.5", 7 -> "7".
 */
function formatDurationNumber(value: number): string {
	const rounded = Math.round(value * 100) / 100;
	return Number.isInteger(rounded) ? String(rounded) : String(rounded);
}

/**
 * Range of the gradual unlock ramp after a buy's hard lockup ends: from half
 * the lockup (long-term holders) to the full lockup (new holders). Uses hours
 * when the lockup is under 2 days. Examples: 7 days -> "3.5 to 7 days",
 * 1 day -> "12 to 24 hours". Returns null for non-positive or invalid input.
 */
export function formatUnlockRampRange(lockupSeconds: number): string | null {
	if (!Number.isFinite(lockupSeconds) || lockupSeconds <= 0) return null;
	if (lockupSeconds < 2 * SECONDS_PER_DAY) {
		const hours = lockupSeconds / 3_600;
		return `${formatDurationNumber(hours / 2)} to ${formatDurationNumber(hours)} hours`;
	}
	const days = lockupSeconds / SECONDS_PER_DAY;
	return `${formatDurationNumber(days / 2)} to ${formatDurationNumber(days)} days`;
}

const UNLOCK_DATE_OPTIONS: Intl.DateTimeFormatOptions = {
	month: 'short',
	day: 'numeric',
	year: 'numeric',
	hour: 'numeric',
	minute: '2-digit',
	hour12: true
};

/**
 * Formats the moment a purchase starts unlocking, in the viewer's local time.
 * Example output: "Jan 2, 2027, 3:04 PM".
 */
export function formatUnlockDate(nowMs: number, lockupSeconds: number): string {
	const safeNow = Number.isFinite(nowMs) ? nowMs : Date.now();
	const safeSeconds = Number.isFinite(lockupSeconds) && lockupSeconds > 0 ? lockupSeconds : 0;
	return new Date(safeNow + safeSeconds * 1000).toLocaleString('en-US', UNLOCK_DATE_OPTIONS);
}

/**
 * Formats the latest moment a purchase is fully unlocked: the lockup end plus
 * the longest ramp, which equals the lockup period itself (a new holder).
 * Longer-term holders finish sooner. Same output style as formatUnlockDate.
 */
export function formatFullyUnlockedDate(nowMs: number, lockupSeconds: number): string {
	const safeSeconds = Number.isFinite(lockupSeconds) && lockupSeconds > 0 ? lockupSeconds : 0;
	return formatUnlockDate(nowMs, safeSeconds * 2);
}

const FIRST_BUY_ACK_PREFIX = 'safest:firstBuyAck';

/** Stable localStorage key for a wallet's first-buy lockup acknowledgment. */
export function firstBuyAckKey(chainId: number, token: string, wallet: string): string {
	return `${FIRST_BUY_ACK_PREFIX}:${chainId}:${token.toLowerCase()}:${wallet.toLowerCase()}`;
}

function getFirstBuyAckStorage(): Storage | null {
	try {
		if (typeof window === 'undefined') return null;
		return window.localStorage;
	} catch {
		return null;
	}
}

/** True when the wallet has already acknowledged the first-buy lockup notice. */
export function hasFirstBuyAck(key: string): boolean {
	const storage = getFirstBuyAckStorage();
	if (!storage) return false;
	try {
		return storage.getItem(key) !== null;
	} catch {
		return false;
	}
}

/** Records the wallet's first-buy lockup acknowledgment. Silently no-ops when storage is unavailable. */
export function setFirstBuyAck(key: string): void {
	const storage = getFirstBuyAckStorage();
	if (!storage) return;
	try {
		storage.setItem(key, String(Date.now()));
	} catch {
		// Private mode or quota exceeded: the acknowledgment simply is not persisted.
	}
}

/** The launch review confirm button is enabled only when the review is open and the rules checkbox is ticked. */
export function canLaunch(reviewOpen: boolean, acknowledged: boolean): boolean {
	return reviewOpen && acknowledged;
}

export interface LaunchReviewParams {
	readonly name: string;
	readonly symbol: string;
	readonly lockupDays: number;
	readonly buyCreatorFeeBps: number;
	readonly sellCreatorFeeBps: number;
	readonly presetLabel: string;
	readonly venue: 0 | 1;
	readonly payoutAddress: string;
	readonly initialBuyEth: string;
	readonly chainName: string;
}

/**
 * Plain-sentence summary of every permanent launch choice, shown in the
 * pre-signature review step. The final line states the immutability rule.
 */
export function buildLaunchReview(params: LaunchReviewParams): string[] {
	const cleanName = params.name.trim();
	const cleanSymbol = params.symbol.trim();
	const initialBuy = params.initialBuyEth.trim();
	const hasFirstBuy = initialBuy !== '' && !/^0*(\.0*)?$/.test(initialBuy);
	const buyFeePct = (params.buyCreatorFeeBps / 100).toFixed(2);
	const sellFeePct = (params.sellCreatorFeeBps / 100).toFixed(2);

	return [
		`Token: ${cleanName} ($${cleanSymbol}).`,
		`${params.lockupDays}-day lockup: buyers can't sell for ${params.lockupDays} days after each buy, then unlock gradually over ${formatUnlockRampRange(params.lockupDays * SECONDS_PER_DAY) ?? 'half to the full lockup period'}.`,
		`Buy fee ${buyFeePct}% and sell fee ${sellFeePct}%, fixed forever.`,
		`${params.presetLabel} curve: the price rises along a fixed bonding curve as ETH is raised toward graduation.`,
		params.venue === 0
			? 'Graduates to Uniswap V4: the LP position is sealed permanently and can never be withdrawn.'
			: 'Graduates to Uniswap V2: LP tokens are permanently burned at graduation.',
		`Creator payout address: ${params.payoutAddress.trim()}.`,
		hasFirstBuy ? `First buy: ${initialBuy} ETH.` : 'First buy: None.',
		`Chain: ${params.chainName}.`,
		'These choices are permanent and can never be changed.'
	];
}