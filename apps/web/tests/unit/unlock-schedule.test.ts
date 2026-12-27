// apps/web/tests/unit/unlock-schedule.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { parseEther } from 'viem';

import type { TradeRow } from '../../src/lib/api.ts';
import {
	BUCKET_WINDOW_SECONDS,
	buildBucketsFromBuyTrades,
	computeRampDurationSeconds,
	computeUnlockTrackerSummary,
	formatCountdown,
	unlockAlertSigningMessage
} from '../../src/lib/protocol/unlockSchedule.ts';

const DAY = 86_400;
const WALLET = '0xAb12Cd34Ef56Ab12Cd34Ef56Ab12Cd34Ef56Ab12';
const TOKEN = '0x1111111111111111111111111111111111111111';

function buyTrade(overrides: Partial<TradeRow> = {}): TradeRow {
	return {
		id: 1,
		chain_id: 8453,
		token: TOKEN,
		side: 'buy',
		trader: WALLET,
		eth_amount: '1',
		token_amount: parseEther('100').toString(),
		impact_bps: 10,
		tx_hash: '0xabc',
		log_index: 0,
		block_number: 1,
		block_timestamp: 0,
		...overrides
	};
}

describe('BUCKET_WINDOW_SECONDS', () => {
	it('is one 24-hour window', () => {
		assert.equal(BUCKET_WINDOW_SECONDS, 86_400);
	});
});

describe('computeRampDurationSeconds', () => {
	const lockup = 7 * DAY;

	it('starts at the full lockup duration at tenure zero', () => {
		assert.equal(computeRampDurationSeconds(lockup, 0), lockup);
	});

	it('shrinks linearly to half the lockup at twice the lockup tenure', () => {
		assert.equal(computeRampDurationSeconds(lockup, lockup), lockup * 0.75);
		assert.equal(computeRampDurationSeconds(lockup, 2 * lockup), lockup / 2);
	});

	it('stays flat at half the lockup beyond two lockup tenures', () => {
		assert.equal(computeRampDurationSeconds(lockup, 5 * lockup), lockup / 2);
	});

	it('handles invalid inputs safely', () => {
		assert.equal(computeRampDurationSeconds(0, lockup), 0);
		assert.equal(computeRampDurationSeconds(Number.NaN, lockup), 0);
		assert.equal(computeRampDurationSeconds(lockup, -100), lockup);
		assert.equal(computeRampDurationSeconds(lockup, Number.NaN), lockup);
	});
});

describe('buildBucketsFromBuyTrades', () => {
	it('keeps only the matching wallet buys, case-insensitively', () => {
		const trades = [
			buyTrade({ block_timestamp: 1_000 }),
			buyTrade({ block_timestamp: 2_000, trader: '0xOTHER000000000000000000000000000000000000' }),
			buyTrade({ block_timestamp: 3_000, side: 'sell' })
		];
		const buckets = buildBucketsFromBuyTrades(trades, WALLET.toLowerCase(), 7 * DAY);
		assert.equal(buckets.length, 1);
		assert.equal(buckets[0].amountWei, parseEther('100'));
	});

	it('sorts by block timestamp and merges buys within 24h of the bucket start', () => {
		const trades = [
			buyTrade({ block_timestamp: 173_800, token_amount: parseEther('50').toString() }),
			buyTrade({ block_timestamp: 87_399, token_amount: parseEther('200').toString() }),
			buyTrade({ block_timestamp: 1_000, token_amount: parseEther('100').toString() })
		];
		const buckets = buildBucketsFromBuyTrades(trades, WALLET, 7 * DAY);
		assert.equal(buckets.length, 2);
		// First bucket merged the 1,000 and 87,399 buys (86,399s apart) and moved to the latest.
		assert.equal(buckets[0].startTs, 87_399);
		assert.equal(buckets[0].amountWei, parseEther('300'));
		assert.equal(buckets[0].lockupDuration, 7 * DAY);
		// The buy 86,401s later starts a fresh bucket.
		assert.equal(buckets[1].startTs, 173_800);
		assert.equal(buckets[1].amountWei, parseEther('50'));
	});

	it('returns no buckets when there are no matching trades', () => {
		assert.deepEqual(buildBucketsFromBuyTrades([], WALLET, 7 * DAY), []);
	});
});

describe('formatCountdown', () => {
	it('formats days, hours, minutes, and seconds', () => {
		assert.equal(formatCountdown(6 * 86_400 + 4 * 3_600 + 12 * 60 + 8), '6d 04h 12m 08s');
		assert.equal(formatCountdown(4 * 3_600 + 5 * 60 + 12), '4h 05m 12s');
		assert.equal(formatCountdown(12 * 60 + 5), '12m 05s');
		assert.equal(formatCountdown(45), '45s');
		assert.equal(formatCountdown(0), '0s');
	});

	it('clamps negative and invalid input to zero', () => {
		assert.equal(formatCountdown(-30), '0s');
		assert.equal(formatCountdown(Number.NaN), '0s');
	});
});

describe('computeUnlockTrackerSummary', () => {
	const symbol = 'DGN';
	const nowSec = 1_800_000;

	it('reports everything unlocked when nothing is locked', () => {
		const summary = computeUnlockTrackerSummary({
			totalBalanceWei: parseEther('500'),
			sellableBalanceWei: parseEther('500'),
			buckets: [],
			tenureSeconds: 0,
			nowSec,
			symbol,
			source: 'balance'
		});
		assert.equal(summary.lockedRemainingWei, 0n);
		assert.equal(summary.headline, '500 $DGN unlocked now (all tokens ready to sell)');
		assert.equal(summary.nextUnlockTs, null);
		assert.equal(summary.nextDateLabel, null);
		assert.equal(summary.countdownLabel, null);
		assert.equal(summary.source, 'balance');
	});

	it('names the next hard unlock date when a bucket lockup is still running', () => {
		const summary = computeUnlockTrackerSummary({
			totalBalanceWei: parseEther('500'),
			sellableBalanceWei: parseEther('200'),
			buckets: [{ startTs: nowSec - DAY, lockupDuration: 7 * DAY, amountWei: parseEther('300') }],
			tenureSeconds: DAY,
			nowSec,
			symbol,
			source: 'onchain'
		});
		assert.equal(summary.lockedRemainingWei, parseEther('300'));
		assert.equal(summary.nextUnlockTs, nowSec - DAY + 7 * DAY);
		assert.equal(summary.nextUnlockAmountWei, parseEther('300'));
		assert.equal(summary.isRamping, false);
		assert.match(summary.headline, /^200 \$DGN unlocked now, 300 \$DGN unlocks on /);
		assert.ok(summary.nextDateLabel !== null);
		assert.equal(summary.countdownLabel, formatCountdown(6 * DAY));
		assert.equal(summary.source, 'onchain');
	});

	it('switches to the ramp wording once every hard lockup has ended', () => {
		const lockup = 7 * DAY;
		const tenure = 8 * DAY;
		const ramp = computeRampDurationSeconds(lockup, tenure); // 7d - 2d = 5d
		const fullUnlockTs = nowSec - DAY - lockup + lockup + ramp; // bought 8d ago
		const summary = computeUnlockTrackerSummary({
			totalBalanceWei: parseEther('500'),
			sellableBalanceWei: parseEther('200'),
			buckets: [{ startTs: nowSec - 8 * DAY, lockupDuration: lockup, amountWei: parseEther('300') }],
			tenureSeconds: tenure,
			nowSec,
			symbol,
			source: 'trades'
		});
		assert.equal(summary.isRamping, true);
		assert.equal(summary.nextUnlockTs, fullUnlockTs);
		assert.equal(summary.nextUnlockAmountWei, parseEther('300'));
		assert.match(summary.headline, /^200 \$DGN unlocked now, 300 \$DGN unlocks through /);
	});

	it('falls back to the still-locked wording without bucket timestamps', () => {
		const summary = computeUnlockTrackerSummary({
			totalBalanceWei: parseEther('500'),
			sellableBalanceWei: parseEther('200'),
			buckets: [],
			tenureSeconds: 0,
			nowSec,
			symbol,
			source: 'trades'
		});
		assert.equal(summary.headline, '200 $DGN unlocked now, 300 $DGN still locked');
		assert.equal(summary.nextUnlockTs, null);
	});

	it('clamps locked remaining to zero when sellable exceeds total', () => {
		const summary = computeUnlockTrackerSummary({
			totalBalanceWei: parseEther('100'),
			sellableBalanceWei: parseEther('150'),
			buckets: [],
			tenureSeconds: 0,
			nowSec,
			symbol,
			source: 'balance'
		});
		assert.equal(summary.lockedRemainingWei, 0n);
		assert.equal(summary.headline, '150 $DGN unlocked now (all tokens ready to sell)');
	});
});

describe('unlockAlertSigningMessage', () => {
	it('matches the UnlockAlertsV1 newline format exactly', () => {
		const message = unlockAlertSigningMessage({
			action: 'opt_in',
			chainId: 8453,
			token: '0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE',
			wallet: '0xCd34Ef56Ab12Cd34Ef56Ab12Cd34Ef56Ab12Cd34',
			timestamp: 1_798_236_000
		});
		assert.equal(
			message,
			'TheSafe.st UnlockAlertsV1\n' +
				'action: opt_in\n' +
				'chainId: 8453\n' +
				'token: 0xab2b04b4528b6a32035ed6fa2e4b59929436ddbe\n' +
				'wallet: 0xcd34ef56ab12cd34ef56ab12cd34ef56ab12cd34\n' +
				'timestamp: 1798236000'
		);
	});

	it('uses the opt_out action when requested', () => {
		const message = unlockAlertSigningMessage({
			action: 'opt_out',
			chainId: 4663,
			token: TOKEN,
			wallet: WALLET,
			timestamp: 0
		});
		assert.ok(message.startsWith('TheSafe.st UnlockAlertsV1\naction: opt_out\n'));
	});
});