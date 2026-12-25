// apps/web/tests/unit/protocol.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { encodeErrorResult, parseEther } from 'viem';

import { ABIS } from '../../src/lib/protocol/abis.ts';
import {
	ceilDiv,
	estimateCurveBuy,
	estimateCurveSell,
	explorerAddressUrl,
	PROTOCOL_CONSTANTS
} from '../../src/lib/protocol/chains.ts';
import {
	buildSealedPoolExplorerUrl,
	buildUniswapSwapUrl,
	dexSwapCtaLabel
} from '../../src/lib/protocol/dexLinks.ts';
import { decodeProtocolError, extractRevertHex } from '../../src/lib/protocol/revertDecoder.ts';

describe('bonding curve math', () => {
	const vEth = parseEther('3');
	const vTok = 1_000_000_000n * 10n ** 18n;

	it('ceilDiv handles zero, exact multiples, and upward rounding', () => {
		assert.equal(ceilDiv(0n, 10n), 0n);
		assert.equal(ceilDiv(20n, 5n), 4n);
		assert.equal(ceilDiv(21n, 5n), 5n);
		assert.equal(ceilDiv(10n ** 36n + 1n, 10n ** 18n), 10n ** 18n + 1n);
	});

	it('estimateCurveBuy is monotonic and respects the 3.00% price impact cap', () => {
		assert.equal(estimateCurveBuy(0n, vEth, vTok, 100).outputWei, 0n);

		const small = estimateCurveBuy(parseEther('0.01'), vEth, vTok, 100);
		const medium = estimateCurveBuy(parseEther('0.03'), vEth, vTok, 100);
		const huge = estimateCurveBuy(parseEther('0.5'), vEth, vTok, 100);

		assert.ok(small.outputWei > 0n);
		assert.ok(medium.outputWei > small.outputWei);
		assert.equal(small.exceedsImpactCap, false);
		assert.ok(small.priceImpactBps < PROTOCOL_CONSTANTS.maxPriceImpactBps);
		assert.equal(huge.exceedsImpactCap, true);
		assert.ok(huge.priceImpactBps > PROTOCOL_CONSTANTS.maxPriceImpactBps);

		// Higher creator fee yields strictly fewer net tokens.
		const zeroFee = estimateCurveBuy(parseEther('0.02'), vEth, vTok, 0);
		const maxFee = estimateCurveBuy(parseEther('0.02'), vEth, vTok, 200);
		assert.ok(zeroFee.outputWei > maxFee.outputWei);
	});

	it('estimateCurveSell is monotonic and enforces the 3.00% price impact cap', () => {
		assert.equal(estimateCurveSell(0n, vEth, vTok, 100).outputWei, 0n);

		const smallSell = estimateCurveSell(1_000_000n * 10n ** 18n, vEth, vTok, 100);
		const largeSell = estimateCurveSell(30_000_000n * 10n ** 18n, vEth, vTok, 100);

		assert.ok(smallSell.outputWei > 0n);
		assert.ok(largeSell.outputWei > smallSell.outputWei);
		assert.equal(smallSell.exceedsImpactCap, false);
		assert.equal(largeSell.exceedsImpactCap, true);
		assert.ok(largeSell.priceImpactBps > PROTOCOL_CONSTANTS.maxPriceImpactBps);
	});
});

describe('Solidity revert decoder', () => {
	it('decodes raw hex custom errors across protocol ABIs', () => {
		const cases: Array<{
			abi: (typeof ABIS)[keyof typeof ABIS];
			errorName: string;
			args?: readonly unknown[];
			expected: RegExp;
		}> = [
			{ abi: ABIS.bondingCurve, errorName: 'BelowDustFloor', expected: /0\.0001 ETH dust floor/i },
			{
				abi: ABIS.bondingCurve,
				errorName: 'PriceImpactTooHigh',
				args: [420n, 300n],
				expected: /3\.00% protocol cap/i
			},
			{ abi: ABIS.bondingCurve, errorName: 'SlippageExceeded', expected: /slippage guard/i },
			{ abi: ABIS.safeSuperToken, errorName: 'OpeningTxCapExceeded', expected: /0\.25% of supply/i },
			{ abi: ABIS.safeSuperToken, errorName: 'WalletCapExceeded', expected: /Whale Wall/i },
			{ abi: ABIS.safeSuperToken, errorName: 'InsufficientSellable', expected: /unlocked sellable balance/i },
			{ abi: ABIS.ctoGovernor, errorName: 'ProposalExpired', expected: /within 7 days/i },
			{ abi: ABIS.ctoGovernor, errorName: 'ProposalSuperseded', expected: /superseded/i },
			{ abi: ABIS.ctoGovernor, errorName: 'MinHoldingAgeNotMet', expected: /14 days/i },
			{ abi: ABIS.ctoGovernor, errorName: 'TimelockNotReady', expected: /48-hour payout/i },
			{ abi: ABIS.autonomousTreasury, errorName: 'CircuitBreakerActive', expected: /T2 Circuit Breaker/i },
			{ abi: ABIS.autonomousTreasury, errorName: 'TwapDeviationTooHigh', expected: /5% from the TWAP/i },
			{ abi: ABIS.boostVault, errorName: 'UpdateSpacingNotMet', expected: /7 days apart/i },
			{ abi: ABIS.boostVault, errorName: 'CommitWindowClosed', expected: /hours 0 to 42/i }
		];

		for (const item of cases) {
			const encoded = encodeErrorResult({
				abi: item.abi,
				errorName: item.errorName,
				args: item.args
			});
			const wrapped = { message: 'execution reverted', cause: { data: encoded } };
			assert.equal(extractRevertHex(wrapped), encoded);
			const human = decodeProtocolError(wrapped);
			assert.match(human, item.expected, `mismatch for ${item.errorName}: ${human}`);
		}
	});

	it('handles MetaMask rejection, insufficient gas, and fallback errors cleanly', () => {
		assert.equal(
			decodeProtocolError({ code: 4001, message: 'User rejected the request.' }),
			'Transaction cancelled in wallet.'
		);
		assert.match(
			decodeProtocolError(new Error('insufficient funds for gas * price + value')),
			/Insufficient ETH/i
		);
		assert.equal(
			decodeProtocolError({ shortMessage: 'RPC node temporarily unavailable' }),
			'RPC node temporarily unavailable'
		);
		assert.equal(decodeProtocolError(null, 'Custom fallback'), 'Custom fallback');
	});
});

describe('DEX deep links and explorer helpers', () => {
	const token = '0x1111111111111111111111111111111111111111';
	const adapter = '0x2222222222222222222222222222222222222222';
	const posMgr = '0x4b2c77d209d3405f41a037ec6c77f7f5b8e2ca80';

	it('builds Uniswap swap URLs on Base and Base Sepolia and Blockscout on Robinhood', () => {
		assert.equal(
			buildUniswapSwapUrl(8453, token),
			`https://app.uniswap.org/swap?chain=base&inputCurrency=NATIVE&outputCurrency=${token}`
		);
		assert.equal(
			buildUniswapSwapUrl(84532, token),
			`https://app.uniswap.org/swap?chain=base_sepolia&inputCurrency=NATIVE&outputCurrency=${token}`
		);
		assert.equal(
			buildUniswapSwapUrl(4663, token),
			`https://robinhoodchain.blockscout.com/token/${token}`
		);
		assert.equal(buildUniswapSwapUrl(31337, token), null);
		assert.equal(dexSwapCtaLabel(84532), 'Trade on Uniswap');
		assert.equal(dexSwapCtaLabel(4663), 'Open on Robinhood Explorer');
	});

	it('builds sealed position NFT, V2 pair, and explorer URLs cleanly', () => {
		assert.equal(
			buildSealedPoolExplorerUrl(84532, {
				venue: 0,
				lpAdapter: adapter,
				sealedPositionId: '42',
				positionManager: posMgr
			}),
			`https://sepolia.basescan.org/nft/${posMgr}/42`
		);
		assert.equal(
			buildSealedPoolExplorerUrl(8453, {
				venue: 1,
				lpAdapter: adapter,
				v2Pair: '0x3333333333333333333333333333333333333333'
			}),
			'https://basescan.org/address/0x3333333333333333333333333333333333333333'
		);
		assert.equal(explorerAddressUrl(31337, token), null);
		assert.equal(explorerAddressUrl(84532, token), `https://sepolia.basescan.org/address/${token}`);
	});
});
