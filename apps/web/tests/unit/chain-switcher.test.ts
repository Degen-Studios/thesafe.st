// apps/web/tests/unit/chain-switcher.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import { computeMaxBuy, ethInForNetTokens, maxEthForImpact } from '../../src/lib/protocol/buyQuote.ts';
import { chainName } from '../../src/lib/protocol/chainNames.ts';
import {
	buildChainSwitchUrl,
	LAST_CHAIN_STORAGE_KEY,
	chainIdFromUrl
} from '../../src/lib/protocol/chainRouting.ts';
import { classifyPresence } from '../../src/lib/protocol/tokenPresence.ts';
import { estimateCurveBuy, PROTOCOL_CONSTANTS } from '../../src/lib/protocol/chains.ts';

const WEI = 10n ** 18n;
const VIRTUAL_ETH = 3n * WEI;
const VIRTUAL_TOKEN = (1000n * 25n * 10n ** 24n) / 24n; // ~1,041.67M tokens

describe('chainName', () => {
	it('names known chains', () => {
		assert.equal(chainName(8453), 'Base');
		assert.equal(chainName(4663), 'Robinhood Chain');
		assert.equal(chainName(84532), 'Base Sepolia');
	});

	it('accepts numeric strings', () => {
		assert.equal(chainName('4663'), 'Robinhood Chain');
	});

	it('falls back for unknown ids and invalid input', () => {
		assert.equal(chainName(12345), 'Chain 12345');
		assert.equal(chainName(null), 'Unknown chain');
		assert.equal(chainName(undefined), 'Unknown chain');
		assert.equal(chainName('not-a-number'), 'Unknown chain');
	});
});

describe('buildChainSwitchUrl', () => {
	it('swaps only the chainId segment of a token route', () => {
		assert.equal(buildChainSwitchUrl('/token/8453/0xabc', '', 4663), '/token/4663/0xabc');
		assert.equal(
			buildChainSwitchUrl('/token/8453/0xabc/holders', '', 4663),
			'/token/4663/0xabc/holders'
		);
		assert.equal(
			buildChainSwitchUrl('/token/8453/0xabc', '?tab=trades', 4663),
			'/token/4663/0xabc?tab=trades'
		);
	});

	it('replaces only the chain query param when present', () => {
		const out = buildChainSwitchUrl('/verify', '?chain=8453&address=0xabc', 4663);
		assert.match(out, /^\/verify\?/);
		assert.match(out, /(^|[&?])chain=4663(&|$)/);
		assert.match(out, /address=0xabc/);
		assert.doesNotMatch(out, /chain=8453/);
	});

	it('adds the chain param when absent', () => {
		assert.equal(buildChainSwitchUrl('/launch', '', 4663), '/launch?chain=4663');
		const out = buildChainSwitchUrl('/', '?foo=1', 4663);
		assert.match(out, /foo=1/);
		assert.match(out, /(^|[&?])chain=4663(&|$)/);
	});
});

describe('chainIdFromUrl', () => {
	it('reads the token route segment first', () => {
		assert.equal(chainIdFromUrl('/token/8453/0xabc', ''), 8453);
		assert.equal(chainIdFromUrl('/token/4663/0xabc', '?chain=8453'), 4663);
	});

	it('falls back to the chain query param', () => {
		assert.equal(chainIdFromUrl('/verify', '?chain=8453&address=0xabc'), 8453);
		assert.equal(chainIdFromUrl('/verify', '?address=0xabc'), null);
		assert.equal(chainIdFromUrl('/verify', '?chain=abc'), null);
	});
});

describe('LAST_CHAIN_STORAGE_KEY', () => {
	it('uses the documented key', () => {
		assert.equal(LAST_CHAIN_STORAGE_KEY, 'safest:lastChainId');
	});
});

describe('classifyPresence', () => {
	it('maps registration signals to presence states', () => {
		assert.equal(classifyPresence({ registered: true, hasCode: true }), 'official');
		assert.equal(classifyPresence({ registered: true, hasCode: false }), 'official');
		assert.equal(classifyPresence({ registered: false, hasCode: true }), 'unofficial');
		assert.equal(classifyPresence({ registered: false, hasCode: false }), 'not_deployed');
		assert.equal(classifyPresence({ registered: null, hasCode: true }), 'unverified');
		assert.equal(classifyPresence({ registered: false, hasCode: null }), 'unverified');
		assert.equal(classifyPresence({ registered: null, hasCode: null }), 'unverified');
	});
});

describe('ethInForNetTokens', () => {
	it('finds the smallest gross ETH that clears each target', () => {
		const targets = [1000n * WEI, 50_000n * WEI, 1_000_000n * WEI / 1000n, 42_000_000n * WEI / 10n];
		for (const target of targets) {
			const ethIn = ethInForNetTokens(target, VIRTUAL_ETH, VIRTUAL_TOKEN, 100);
			const at = estimateCurveBuy(ethIn, VIRTUAL_ETH, VIRTUAL_TOKEN, 100);
			assert.ok(at.outputWei >= target, `target ${target}: output ${at.outputWei} too small`);
			const below = estimateCurveBuy(ethIn - 1n, VIRTUAL_ETH, VIRTUAL_TOKEN, 100);
			assert.ok(below.outputWei < target, `target ${target}: ethIn - 1 already clears it`);
		}
	});

	it('returns 0 for non-positive targets', () => {
		assert.equal(ethInForNetTokens(0n, VIRTUAL_ETH, VIRTUAL_TOKEN, 100), 0n);
		assert.equal(ethInForNetTokens(-1n, VIRTUAL_ETH, VIRTUAL_TOKEN, 100), 0n);
	});
});

describe('maxEthForImpact', () => {
	it('stays within the impact cap and is maximal', () => {
		const ethIn = maxEthForImpact(VIRTUAL_ETH, VIRTUAL_TOKEN, 100, 300);
		const quote = estimateCurveBuy(ethIn, VIRTUAL_ETH, VIRTUAL_TOKEN, 100);
		assert.ok(quote.priceImpactBps <= 300);
		const next = estimateCurveBuy(ethIn + 1n, VIRTUAL_ETH, VIRTUAL_TOKEN, 100);
		assert.ok(next.priceImpactBps > 300);
	});
});

describe('computeMaxBuy', () => {
	const baseParams = {
		virtualEth: VIRTUAL_ETH,
		virtualToken: VIRTUAL_TOKEN,
		creatorFeeBps: 100,
		walletBalance: 0n,
		totalSupply: PROTOCOL_CONSTANTS.totalSupply,
		inOpeningPhase: false,
		openingPerBlockCapBps: 10000,
		blockBuyVolumeThisBlock: 0n,
		walletBoughtThisBlock: false,
		ethRaised: 0n,
		graduationTarget: 1_000_000n * WEI
	};

	it('respects the 1% wallet cap with the default margin', () => {
		const result = computeMaxBuy({ ...baseParams });
		assert.equal(result.limitedBy, 'none');
		assert.equal(result.atCap, false);
		const walletCapTokens = (PROTOCOL_CONSTANTS.totalSupply * 100n) / 10_000n;
		const withMargin = (walletCapTokens * 9900n) / 10_000n;
		assert.ok(result.tokensOut >= withMargin);
		assert.ok(result.tokensOut <= walletCapTokens);
		assert.ok(result.hints.some((h) => h.includes('safety margin')));
		for (const hint of result.hints) {
			assert.doesNotMatch(hint, /[\u2013\u2014]/);
		}
	});

	it('is limited by the 0.25% tx cap in the opening phase', () => {
		const result = computeMaxBuy({
			...baseParams,
			inOpeningPhase: true,
			openingPerBlockCapBps: 10000
		});
		const txCapTokens = (PROTOCOL_CONSTANTS.totalSupply * 25n) / 10_000n;
		assert.ok(result.tokensOut <= txCapTokens);
		// Opening wallet cap is 50 bps; the tighter 25 bps tx cap must bind.
		const walletCapTokens = (PROTOCOL_CONSTANTS.totalSupply * 50n) / 10_000n;
		assert.ok(result.tokensOut < walletCapTokens);

		const atCap = computeMaxBuy({
			...baseParams,
			inOpeningPhase: true,
			openingPerBlockCapBps: 10000,
			blockBuyVolumeThisBlock: (PROTOCOL_CONSTANTS.totalSupply * 10_000n) / 10_000n
		});
		assert.equal(atCap.atCap, true);
		assert.equal(atCap.limitedBy, 'block_cap');
	});

	it('respects the price impact cap', () => {
		const shallowEth = 1n * WEI;
		const shallowToken = 10n * WEI * 10n ** 6n; // shallow reserves so impact binds first
		const result = computeMaxBuy({
			...baseParams,
			virtualEth: shallowEth,
			virtualToken: shallowToken
		});
		assert.equal(result.limitedBy, 'impact_cap');
		const quote = estimateCurveBuy(result.ethIn, shallowEth, shallowToken, 100);
		assert.ok(quote.priceImpactBps <= PROTOCOL_CONSTANTS.maxPriceImpactBps);
		assert.ok(result.hints.some((h) => h.includes('3.00%')));
	});

	it('reports atCap when the wallet balance equals the cap', () => {
		const walletCapTokens = (PROTOCOL_CONSTANTS.totalSupply * 100n) / 10_000n;
		const result = computeMaxBuy({ ...baseParams, walletBalance: walletCapTokens });
		assert.equal(result.ethIn, 0n);
		assert.equal(result.tokensOut, 0n);
		assert.equal(result.atCap, true);
		assert.equal(result.limitedBy, 'wallet_cap');
	});

	it('reduces the amount when a safety margin is applied', () => {
		const withMargin = computeMaxBuy({ ...baseParams, marginBps: 100 });
		const withoutMargin = computeMaxBuy({ ...baseParams, marginBps: 0 });
		assert.ok(withMargin.ethIn < withoutMargin.ethIn);
		assert.ok(withMargin.tokensOut < withoutMargin.tokensOut);
	});

	it('blocks a second opening-phase buy in the same block', () => {
		const result = computeMaxBuy({
			...baseParams,
			inOpeningPhase: true,
			walletBoughtThisBlock: true
		});
		assert.equal(result.ethIn, 0n);
		assert.equal(result.limitedBy, 'one_buy_per_block');
		assert.ok(result.hints.some((h) => h.includes('one buy per block')));
	});
});