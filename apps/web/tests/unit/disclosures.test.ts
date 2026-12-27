// apps/web/tests/unit/disclosures.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import {
	buildLaunchReview,
	canLaunch,
	firstBuyAckKey,
	formatUnlockDate,
	lockupDaysFromSeconds,
	TLDR_TITLE,
	tldrBullets
} from '../../src/lib/protocol/disclosures.ts';

describe('TLDR_TITLE', () => {
	it('matches the spec wording exactly', () => {
		assert.equal(TLDR_TITLE, 'TLDR: how a SafeSuperToken works');
	});
});

describe('tldrBullets', () => {
	it('returns 8 bullets with generic lockup wording when lockupDays is null', () => {
		const bullets = tldrBullets(null);
		assert.equal(bullets.length, 8);
		assert.match(bullets[0].text, /this token's lockup period/);
		for (const bullet of bullets) {
			assert.ok(bullet.text.length > 0);
			assert.ok(bullet.detail.length > 0);
		}
	});

	it('substitutes actual lockup days when lockupDays is a number', () => {
		const bullets = tldrBullets(7);
		assert.match(bullets[0].text, /Every buy is locked for 7 days/);
		assert.doesNotMatch(bullets[0].text, /this token's lockup period/);
		const bullets14 = tldrBullets(14);
		assert.match(bullets14[0].text, /Every buy is locked for 14 days/);
	});

	it('contains no em or en dashes in any bullet', () => {
		for (const lockup of [null, 3, 7, 14]) {
			for (const bullet of tldrBullets(lockup)) {
				assert.doesNotMatch(bullet.text, /[\u2013\u2014]/, `em/en dash in bullet text: ${bullet.text}`);
				assert.doesNotMatch(bullet.detail, /[\u2013\u2014]/, `em/en dash in detail: ${bullet.detail}`);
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

	it('keeps bullets 2 through 8 identical regardless of lockup days', () => {
		const withNull = tldrBullets(null);
		const withDays = tldrBullets(10);
		for (let i = 1; i < 8; i += 1) {
			assert.equal(withDays[i].text, withNull[i].text);
			assert.equal(withDays[i].detail, withNull[i].detail);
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
	it('is true only when review is open and checkbox is ticked', () => {
		assert.equal(canLaunch(true, true), true);
		assert.equal(canLaunch(true, false), false);
		assert.equal(canLaunch(false, true), false);
		assert.equal(canLaunch(false, false), false);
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
		assert.match(all, /7-day lockup: buyers can't sell for 7 days after each buy, then unlock gradually\./);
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
