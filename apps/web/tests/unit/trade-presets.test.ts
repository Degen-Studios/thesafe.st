// apps/web/tests/unit/trade-presets.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import { computeMaxBuy } from '../../src/lib/protocol/buyQuote.ts';
import { estimateCurveSell, PROTOCOL_CONSTANTS } from '../../src/lib/protocol/chains.ts';
import {
	BUY_PRESET_ETH,
	capBuyByEthBalance,
	FALLBACK_GAS_RESERVE_WEI,
	formatTokenInput,
	GAS_RESERVE_UNITS,
	gasReserveWei,
	IMPACT_MARGIN_BPS,
	maxSafeSell,
	SELL_PRESET_PERCENTS,
	sellPercentAmount
} from '../../src/lib/protocol/tradePresets.ts';

// Realistic standard-preset reserves: 3 ETH virtual, ~1.041666666e27 token virtual.
const VIRTUAL_ETH = 3n * 10n ** 18n;
const VIRTUAL_TOKEN = 1_041_666_666_666_666_666_666_666_666n;
const TOTAL_SUPPLY = 1_000_000_000n * 10n ** 18n;
const CREATOR_FEE_BPS = 100;
const GAS_PRICE_WEI = 1_000_000_000n; // 1 gwei
const IMPACT_CAP = PROTOCOL_CONSTANTS.maxPriceImpactBps - IMPACT_MARGIN_BPS; // 295 bps

describe('trade presets', () => {
	it('exposes the sell percent and buy ETH presets', () => {
		assert.deepEqual(SELL_PRESET_PERCENTS, [25, 50, 75]);
		assert.deepEqual(BUY_PRESET_ETH, ['0.001', '0.005', '0.01']);
		assert.equal(IMPACT_MARGIN_BPS, 5);
		assert.equal(IMPACT_CAP, 295);
	});
});

describe('sellPercentAmount', () => {
	it('takes the exact percentage of the sellable balance', () => {
		const sellable = 10n ** 24n;
		assert.equal(sellPercentAmount(sellable, 25), sellable / 4n);
		assert.equal(sellPercentAmount(sellable, 50), sellable / 2n);
		assert.equal(sellPercentAmount(sellable, 75), (sellable * 75n) / 100n);
	});

	it('truncates toward zero', () => {
		assert.equal(sellPercentAmount(99n, 25), 24n);
	});

	it('returns zero for a non-positive balance', () => {
		assert.equal(sellPercentAmount(0n, 50), 0n);
		assert.equal(sellPercentAmount(-5n, 50), 0n);
	});
});

describe('maxSafeSell', () => {
	it('returns the full sellable amount when the impact is already small', () => {
		const sellable = 10n ** 24n; // Tiny slice of the curve; impact near 1 bps.
		const result = maxSafeSell({
			sellableWei: sellable,
			virtualEth: VIRTUAL_ETH,
			virtualToken: VIRTUAL_TOKEN,
			sellCreatorFeeBps: CREATOR_FEE_BPS
		});
		assert.equal(result, sellable);
	});

	it('finds the boundary when the sellable amount is huge', () => {
		const huge = 10n ** 28n;
		const result = maxSafeSell({
			sellableWei: huge,
			virtualEth: VIRTUAL_ETH,
			virtualToken: VIRTUAL_TOKEN,
			sellCreatorFeeBps: CREATOR_FEE_BPS
		});
		assert.ok(result > 0n);
		assert.ok(result < huge);
		assert.ok(
			estimateCurveSell(result, VIRTUAL_ETH, VIRTUAL_TOKEN, CREATOR_FEE_BPS).priceImpactBps <= IMPACT_CAP
		);
		// Impact is flat per wei near the boundary, so probe slightly larger.
		assert.ok(
			estimateCurveSell(result + 10n ** 24n, VIRTUAL_ETH, VIRTUAL_TOKEN, CREATOR_FEE_BPS).priceImpactBps >
				IMPACT_CAP
		);
	});

	it('never exceeds the sellable balance', () => {
		for (const sellable of [10n ** 20n, 10n ** 26n, 10n ** 27n]) {
			const result = maxSafeSell({
				sellableWei: sellable,
				virtualEth: VIRTUAL_ETH,
				virtualToken: VIRTUAL_TOKEN,
				sellCreatorFeeBps: CREATOR_FEE_BPS
			});
			assert.ok(result <= sellable);
		}
	});

	it('returns zero for non-positive balances or reserves', () => {
		const base = {
			virtualEth: VIRTUAL_ETH,
			virtualToken: VIRTUAL_TOKEN,
			sellCreatorFeeBps: CREATOR_FEE_BPS
		};
		assert.equal(maxSafeSell({ ...base, sellableWei: 0n }), 0n);
		assert.equal(maxSafeSell({ ...base, sellableWei: -1n }), 0n);
		assert.equal(maxSafeSell({ ...base, sellableWei: 10n ** 24n, virtualEth: 0n }), 0n);
		assert.equal(maxSafeSell({ ...base, sellableWei: 10n ** 24n, virtualToken: 0n }), 0n);
	});
});

describe('formatTokenInput', () => {
	it('formats wei amounts at full precision', () => {
		assert.equal(formatTokenInput(10n ** 18n), '1');
		assert.equal(formatTokenInput(1_500_000_000_000_000_000n), '1.5');
		assert.equal(formatTokenInput(123_456_789n), '0.000000000123456789');
	});
});

describe('gasReserveWei', () => {
	it('scales 600k gas units by the gas price', () => {
		assert.equal(GAS_RESERVE_UNITS, 600_000n);
		assert.equal(gasReserveWei(GAS_PRICE_WEI), GAS_PRICE_WEI * 600_000n);
	});

	it('falls back when the gas price is null or zero', () => {
		assert.equal(gasReserveWei(null), FALLBACK_GAS_RESERVE_WEI);
		assert.equal(gasReserveWei(0n), FALLBACK_GAS_RESERVE_WEI);
		assert.equal(FALLBACK_GAS_RESERVE_WEI, 300_000_000_000_000n);
	});
});

describe('capBuyByEthBalance', () => {
	// Opening-phase buys where the per-block cap binds, mirroring the deployed
	// manifests: Base allows 50 bps per block, Robinhood Chain 15 bps.
	const baseParams = {
		virtualEth: VIRTUAL_ETH,
		virtualToken: VIRTUAL_TOKEN,
		creatorFeeBps: CREATOR_FEE_BPS,
		walletBalance: 0n,
		totalSupply: TOTAL_SUPPLY,
		inOpeningPhase: true,
		blockBuyVolumeThisBlock: 0n,
		walletBoughtThisBlock: false,
		ethRaised: 0n,
		graduationTarget: 12n * 10n ** 18n
	};
	const baseBuy = computeMaxBuy({ ...baseParams, openingPerBlockCapBps: 50, blockBuyVolumeThisBlock: 4_500_000_000_000_000_000_000_000n });
	const rhBuy = computeMaxBuy({ ...baseParams, openingPerBlockCapBps: 15 });

	it('respects the Base per-block cap before the balance cap', () => {
		// 50 bps block cap with 45 bps already bought this block leaves 5 bps.
		const remaining = 500_000_000_000_000_000_000_000n;
		assert.ok(baseBuy.ethIn > 0n);
		assert.ok(baseBuy.tokensOut > 0n);
		assert.ok(baseBuy.tokensOut <= remaining);
	});

	it('respects the Robinhood Chain per-block cap before the balance cap', () => {
		// 15 bps of supply is the whole per-block allowance on Robinhood Chain.
		const blockCap = 1_500_000_000_000_000_000_000_000n;
		assert.ok(rhBuy.ethIn > 0n);
		assert.ok(rhBuy.tokensOut > 0n);
		assert.ok(rhBuy.tokensOut <= blockCap);
	});

	it('leaves a large balance unchanged', () => {
		const capped = capBuyByEthBalance(rhBuy, 10n * 10n ** 18n, GAS_PRICE_WEI);
		assert.equal(capped, rhBuy);
		assert.equal(capped.ethIn, rhBuy.ethIn);
	});

	it('caps a small balance to the balance minus the gas reserve', () => {
		const balance = 4_000_000_000_000_000n; // 0.004 ETH
		const spendable = balance - GAS_PRICE_WEI * GAS_RESERVE_UNITS;
		assert.ok(spendable < rhBuy.ethIn);
		const capped = capBuyByEthBalance(rhBuy, balance, GAS_PRICE_WEI);
		assert.equal(capped.ethIn, spendable);
		assert.equal(capped.tokensOut, 0n);
		assert.equal(capped.limitedBy, 'balance');
		assert.ok(capped.hints.includes('Limited by your ETH balance after a gas reserve.'));
	});

	it('gives zero spendable when the balance is below the reserve', () => {
		const capped = capBuyByEthBalance(rhBuy, 100_000_000_000_000n, GAS_PRICE_WEI);
		assert.equal(capped.ethIn, 0n);
		assert.equal(capped.limitedBy, 'balance');
	});

	it('leaves the quote unchanged without a wallet', () => {
		const capped = capBuyByEthBalance(rhBuy, null, GAS_PRICE_WEI);
		assert.equal(capped, rhBuy);
	});

	it('uses the fallback reserve when the gas price is null', () => {
		const balance = 1_000_000_000_000_000n; // 0.001 ETH
		const capped = capBuyByEthBalance(rhBuy, balance, null);
		assert.equal(capped.ethIn, balance - FALLBACK_GAS_RESERVE_WEI);
		assert.equal(capped.limitedBy, 'balance');
	});
});