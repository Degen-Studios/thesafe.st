// apps/web/tests/unit/disclosures.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import {
	buildLaunchReview,
	canLaunch,
	firstBuyAckKey,
	formatFullyUnlockedDate,
	formatUnlockDate,
	formatUnlockRampRange,
	LAUNCH_ACK_STATEMENTS,
	lockupDaysFromSeconds,
	OPENING_PER_BLOCK_CAP_BPS,
	TLDR_TITLE,
	tldrBullets
} from '../../src/lib/protocol/disclosures.ts';
import { PROTOCOL_CONSTANTS } from '../../src/lib/protocol/chains.ts';

describe('TLDR_TITLE', () => {
	it('matches the spec wording exactly', () => {
		assert.equal(TLDR_TITLE, 'TLDR: how a SafeSuperToken works');
	});
});

describe('tldrBullets', () => {
	it('returns 13 bullets in the documented order', () => {
		const bullets = tldrBullets(null);
		assert.equal(bullets.length, 13);
		assert.match(
			bullets[0].text,
			/Fixed supply: 1B per chain, separate markets, no bridge in v1\. No one can mint more\./
		);
		assert.match(bullets[1].text, /this token's lockup period/);
		assert.match(bullets[2].text, /Unlocking is gradual/);
		assert.match(bullets[3].text, /same day share one timer/);
		assert.match(bullets[4].text, /Buying is never paused or closed, and selling always works/);
		assert.match(bullets[5].text, /No wallet can hold more than 1% of supply/);
		assert.match(bullets[6].text, /move the price more than 3%/);
		assert.match(bullets[7].text, /Fees are set at launch and can never be changed\. Fees are paid in ETH/);
		assert.match(bullets[8].text, /optional first buy, capped at 0\.25% of supply/);
		assert.match(bullets[9].text, /no graduation deadline and no refund mode/);
		assert.match(bullets[10].text, /liquidity is sealed permanently/);
		assert.match(bullets[11].text, /No admin keys and no proxy/);
		assert.match(bullets[12].text, /Rug-resistant by verifiable on-chain design, not risk-free/);
		for (const bullet of bullets) {
			assert.ok(bullet.text.length > 0);
			assert.ok(bullet.detail.length > 0);
		}
	});

	it('substitutes actual lockup days when lockupDays is a number', () => {
		const bullets = tldrBullets(7);
		assert.match(bullets[1].text, /Every buy is locked for 7 days/);
		assert.doesNotMatch(bullets[1].text, /this token's lockup period/);
		const bullets14 = tldrBullets(14);
		assert.match(bullets14[1].text, /Every buy is locked for 14 days/);
	});

	it('contains no em or en dashes in any bullet', () => {
		for (const lockup of [null, 3, 7, 14]) {
			for (const chainId of [null, 8453, 4663]) {
				for (const bullet of tldrBullets(lockup, chainId)) {
					assert.doesNotMatch(bullet.text, /[\u2013\u2014]/, `em/en dash in bullet text: ${bullet.text}`);
					assert.doesNotMatch(bullet.detail, /[\u2013\u2014]/, `em/en dash in detail: ${bullet.detail}`);
				}
			}
		}
	});

	it('states tokens are not risk-free and never claim audited', () => {
		const all = tldrBullets(7)
			.flatMap((b) => [b.text, b.detail])
			.join(' ');
		assert.match(all, /not risk-free/);
		assert.doesNotMatch(all, /\baudited\b/i);
	});

	it('keeps every bullet except lockup and unlock identical regardless of lockup days', () => {
		const withNull = tldrBullets(null);
		const withDays = tldrBullets(10);
		for (let i = 0; i < withNull.length; i += 1) {
			if (i === 1 || i === 2) continue;
			assert.equal(withDays[i].text, withNull[i].text);
			assert.equal(withDays[i].detail, withNull[i].detail);
		}
	});

	it('adds the gradual unlock bullet directly after the lockup bullet', () => {
		const seven = tldrBullets(7);
		assert.equal(
			seven[2].text,
			"Unlocking is gradual. When a buy's lockup ends, its tokens unlock steadily over the next 3.5 to 7 days, so nothing unlocks all at once. Longer-term holders get the shorter end."
		);
		assert.equal(
			seven[2].detail,
			"Tokens unlock at a steady rate from start to finish. The unlock takes the full lockup period for a new holder and shrinks as you hold longer, down to half the lockup once you've held for twice the lockup period. Once tokens unlock they stay sellable, with no relock."
		);
		assert.match(tldrBullets(14)[2].text, /over the next 7 to 14 days,/);
		assert.match(tldrBullets(3)[2].text, /over the next 1\.5 to 3 days,/);
		assert.match(tldrBullets(9)[2].text, /over the next 4\.5 to 9 days,/);
		assert.match(tldrBullets(null)[2].text, /over the next half to the full lockup period,/);
	});

	it('trims the same-day timer bullet to the shared-timer wording', () => {
		for (const lockup of [null, 7]) {
			const bullets = tldrBullets(lockup);
			assert.equal(bullets[3].text, 'Buys made on the same day share one timer, which counts from your latest buy that day.');
			assert.doesNotMatch(bullets[3].detail, /relock|ramp/i);
		}
	});

	it('describes same-day bucketing, immutable fees, and sealed liquidity accurately', () => {
		const texts = tldrBullets(null).map((b) => b.text).join(' ');
		const details = tldrBullets(null).map((b) => b.detail).join(' ');
		assert.match(texts, /same day/i);
		assert.match(details, /latest buy/i);
		assert.match(details, /0% to 2%/);
		assert.match(details, /adapter contract that has no withdraw function/i);
		assert.match(details, /permanently burned/i);
	});

	it('derives every TLDR number from PROTOCOL_CONSTANTS and the per-block caps', () => {
		const texts = tldrBullets(null).map((b) => b.text).join(' ');
		const details = tldrBullets(null).map((b) => b.detail).join(' ');

		// Total supply comes from PROTOCOL_CONSTANTS.totalSupply (wei).
		const supply = Number(PROTOCOL_CONSTANTS.totalSupply / 10n ** 18n).toLocaleString('en-US');
		assert.ok(details.includes(`fixed supply of ${supply} tokens`));
		assert.ok(texts.includes('1B per chain, separate markets, no bridge in v1.'));

		// Burn percent from burnFeeBps, formatted with two decimals like "0.30%".
		const burnPct = `${(Number(PROTOCOL_CONSTANTS.burnFeeBps) / 100).toFixed(2)}%`;
		assert.ok(texts.includes(`plus a ${burnPct} burn in tokens`));
		assert.ok(details.includes(`plus a ${burnPct} burn taken in tokens`));

		// Creator fee cap from maxCreatorFeeBps.
		const creatorCapPct = `${PROTOCOL_CONSTANTS.maxCreatorFeeBps / 100}%`;
		assert.ok(details.includes(`range from 0% to ${creatorCapPct} on each side`));

		// Optional first buy cap from openingMaxTxBps (25 bps -> 0.25%).
		assert.ok(texts.includes(`capped at ${PROTOCOL_CONSTANTS.openingMaxTxBps / 100}% of supply`));

		// Opening per-block caps from ChainConfigLib values, naming both chains.
		assert.ok(
			details.includes(
				`capped at ${OPENING_PER_BLOCK_CAP_BPS.base / 100}% of supply on Base and ${OPENING_PER_BLOCK_CAP_BPS.robinhood / 100}% on Robinhood Chain.`
			)
		);
		assert.ok(details.includes('each wallet can buy only once per block'));
	});

	it('names both chain caps for any chainId so messaging stays identical', () => {
		const forBase = tldrBullets(7, 8453)[5].detail;
		const forRobinhood = tldrBullets(7, 4663)[5].detail;
		assert.equal(forBase, forRobinhood);
		assert.match(forBase, /on Base and .*on Robinhood Chain\./);
	});

	it('mentions the v1.1 velocity stretch toward 14 days in the lockup detail', () => {
		const detail = tldrBullets(null)[1].detail;
		assert.match(detail, /v1\.1 launches, rapid buying can stretch the lockup toward 14 days/);
		assert.match(detail, /within the chosen 3 to 14 day range/);
	});

	it('describes opening caps lasting until 25% of the curve is sold', () => {
		const bullets = tldrBullets(null);
		assert.equal(
			bullets[5].text,
			'No wallet can hold more than 1% of supply. Opening caps (0.5% per wallet, 0.25% per buy) last until 25% of the curve is sold.'
		);
		assert.match(bullets[5].detail, /last until 25% of the bonding curve is sold/);
		assert.match(bullets[5].detail, /125M tokens on v1\.1/);
		assert.match(bullets[5].detail, /first 15 minutes after launch on v1/);
		assert.ok(bullets[5].detail.includes('each wallet can buy only once per block'));
		assert.ok(
			bullets[5].detail.includes(
				`capped at ${OPENING_PER_BLOCK_CAP_BPS.base / 100}% of supply on Base and ${OPENING_PER_BLOCK_CAP_BPS.robinhood / 100}% on Robinhood Chain.`
			)
		);
	});
});

describe('LAUNCH_ACK_STATEMENTS', () => {
	it('lists exactly three statements with the wallet cap built from the constant', () => {
		assert.equal(LAUNCH_ACK_STATEMENTS.length, 3);
		assert.equal(
			LAUNCH_ACK_STATEMENTS[0],
			'These settings are permanent and enforced on-chain. Nobody can change them, including me.'
		);
		assert.equal(
			LAUNCH_ACK_STATEMENTS[1],
			`The ${PROTOCOL_CONSTANTS.whaleWallBps / 100}% wallet cap and buy lockups apply to every wallet, including mine.`
		);
		assert.equal(LAUNCH_ACK_STATEMENTS[2], 'There are no refunds, and launching is not risk-free.');
		for (const statement of LAUNCH_ACK_STATEMENTS) {
			assert.doesNotMatch(statement, /[\u2013\u2014]/);
		}
	});
});

describe('lockupDaysFromSeconds', () => {
	it('converts whole-day seconds to days', () => {
		assert.equal(lockupDaysFromSeconds(7 * 86_400), 7);
		assert.equal(lockupDaysFromSeconds(14 * 86_400), 14);
		assert.equal(lockupDaysFromSeconds(3 * 86_400), 3);
	});

	it('rounds to the nearest day', () => {
		assert.equal(lockupDaysFromSeconds(Math.round(5.4 * 86_400)), 5);
		assert.equal(lockupDaysFromSeconds(Math.round(5.6 * 86_400)), 6);
	});

	it('returns 0 for non-positive or invalid input', () => {
		assert.equal(lockupDaysFromSeconds(0), 0);
		assert.equal(lockupDaysFromSeconds(-86_400), 0);
		assert.equal(lockupDaysFromSeconds(Number.NaN), 0);
		assert.equal(lockupDaysFromSeconds(Number.POSITIVE_INFINITY), 0);
	});
});

describe('formatUnlockDate', () => {
	it('formats the unlock moment in en-US style', () => {
		const nowMs = Date.UTC(2027, 0, 2, 20, 4, 0); // Jan 2, 2027 20:04 UTC
		const out = formatUnlockDate(nowMs, 0);
		assert.match(out, /Jan 2, 2027/);
		assert.match(out, /\d{1,2}:\d{2} (AM|PM)/);
	});

	it('adds the lockup seconds to the base time', () => {
		const base = Date.UTC(2027, 0, 2, 12, 0, 0);
		const out = formatUnlockDate(base, 86_400); // +1 day
		assert.match(out, /Jan 3, 2027/);
	});

	it('tolerates non-finite inputs without throwing', () => {
		assert.doesNotThrow(() => formatUnlockDate(Number.NaN, Number.NaN));
	});
});

describe('formatUnlockRampRange', () => {
	const day = 86_400;

	it('formats a 7-day lockup as 3.5 to 7 days', () => {
		assert.equal(formatUnlockRampRange(7 * day), '3.5 to 7 days');
	});

	it('formats a 14-day lockup as 7 to 14 days', () => {
		assert.equal(formatUnlockRampRange(14 * day), '7 to 14 days');
	});

	it('formats odd-day lockups with a .5 half', () => {
		assert.equal(formatUnlockRampRange(3 * day), '1.5 to 3 days');
		assert.equal(formatUnlockRampRange(5 * day), '2.5 to 5 days');
		assert.equal(formatUnlockRampRange(9 * day), '4.5 to 9 days');
		assert.equal(formatUnlockRampRange(13 * day), '6.5 to 13 days');
	});

	it('uses hours when the lockup is under 2 days', () => {
		assert.equal(formatUnlockRampRange(1 * day), '12 to 24 hours');
		assert.equal(formatUnlockRampRange(1.5 * day), '18 to 36 hours');
	});

	it('uses days from a 2-day lockup up', () => {
		assert.equal(formatUnlockRampRange(2 * day), '1 to 2 days');
	});

	it('returns null for non-positive or invalid input', () => {
		assert.equal(formatUnlockRampRange(0), null);
		assert.equal(formatUnlockRampRange(-day), null);
		assert.equal(formatUnlockRampRange(Number.NaN), null);
	});
});

describe('formatFullyUnlockedDate', () => {
	it('is one lockup period after the unlock start', () => {
		const base = Date.UTC(2027, 0, 2, 12, 0, 0);
		const start = formatUnlockDate(base, 7 * 86_400);
		const full = formatFullyUnlockedDate(base, 7 * 86_400);
		assert.equal(start, formatUnlockDate(base + 7 * 86_400_000, 0));
		assert.equal(full, formatUnlockDate(base + 14 * 86_400_000, 0));
		assert.notEqual(start, full);
	});

	it('tolerates non-finite inputs without throwing', () => {
		assert.doesNotThrow(() => formatFullyUnlockedDate(Number.NaN, Number.NaN));
	});
});

describe('firstBuyAckKey', () => {
	it('builds the documented key format', () => {
		assert.equal(
			firstBuyAckKey(8453, '0xAbC123', '0xDeF456'),
			'safest:firstBuyAck:8453:0xabc123:0xdef456'
		);
	});

	it('lowercases token and wallet addresses', () => {
		const key = firstBuyAckKey(4663, '0xAAAA', '0xBBBB');
		assert.equal(key, 'safest:firstBuyAck:4663:0xaaaa:0xbbbb');
	});
});

describe('canLaunch', () => {
	it('is true only when review is open and all three acks are ticked', () => {
		assert.equal(canLaunch(true, [true, true, true]), true);
		assert.equal(canLaunch(true, [true, true, false]), false);
		assert.equal(canLaunch(true, [false, true, true]), false);
		assert.equal(canLaunch(false, [true, true, true]), false);
	});

	it('requires exactly three ack entries', () => {
		assert.equal(canLaunch(true, []), false);
		assert.equal(canLaunch(true, [true, true]), false);
		assert.equal(canLaunch(true, [true, true, true, true]), false);
	});
});

describe('buildLaunchReview', () => {
	const baseParams = {
		name: 'Degen Coin',
		symbol: 'DGN',
		lockupDays: 7,
		buyCreatorFeeBps: 100,
		sellCreatorFeeBps: 100,
		presetLabel: 'Standard',
		venue: 0 as const,
		payoutAddress: '0x1234567890abcdef1234567890abcdef12345678',
		initialBuyEth: '0.05',
		chainName: 'Base'
	};

	it('lists every permanent choice as plain sentences', () => {
		const lines = buildLaunchReview(baseParams);
		const all = lines.join('\n');
		assert.match(all, /Degen Coin \(\$DGN\)/);
		assert.match(all, /Fixed 1B supply on Base only \(no bridge in v1\)\./);
		assert.match(all, /Base 7-day lockup \(scales up to 14 days during fast buying\), then unlocks gradually over 3\.5 to 7 days\./);
		assert.match(all, /Buy fee 1\.00% and sell fee 1\.00%, fixed forever\./);
		assert.match(all, /Standard curve:/);
		assert.match(all, /Creator payout address: 0x1234567890abcdef1234567890abcdef12345678\./);
		assert.match(all, /First buy: 0\.05 ETH\./);
		assert.match(all, /Chain: Base\./);
		assert.equal(lines[lines.length - 1], 'These choices are permanent and can never be changed.');
	});

	it('names Uniswap V4 for venue 0 and V2 for venue 1', () => {
		const v4 = buildLaunchReview({ ...baseParams, venue: 0 }).join('\n');
		assert.match(v4, /Graduates to Uniswap V4/);
		const v2 = buildLaunchReview({ ...baseParams, venue: 1 }).join('\n');
		assert.match(v2, /Graduates to Uniswap V2/);
	});

	it('states the gradual unlock range for other lockups', () => {
		assert.ok(buildLaunchReview({ ...baseParams, lockupDays: 14 }).includes('Base 14-day lockup (scales up to 14 days during fast buying), then unlocks gradually over 7 to 14 days.'));
		assert.ok(buildLaunchReview({ ...baseParams, lockupDays: 5 }).includes('Base 5-day lockup (scales up to 14 days during fast buying), then unlocks gradually over 2.5 to 5 days.'));
	});

	it('uses only template sentences with no em or en dashes', () => {
		const all = buildLaunchReview(baseParams).join('\n');
		assert.doesNotMatch(all, /[\u2013\u2014]/);
	});

	it('shows None when the first buy is empty or zero', () => {
		for (const value of ['', '  ', '0', '0.0', '0.00']) {
			const lines = buildLaunchReview({ ...baseParams, initialBuyEth: value });
			assert.ok(lines.includes('First buy: None.'), value);
		}
	});

	it('shows the first buy amount when one is set', () => {
		const lines = buildLaunchReview({ ...baseParams, initialBuyEth: '0.01' });
		assert.ok(lines.includes('First buy: 0.01 ETH.'));
		assert.ok(!lines.some((line) => /Initial buy/.test(line)));
	});
});
