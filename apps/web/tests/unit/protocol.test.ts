// apps/web/tests/unit/protocol.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { encodeErrorResult, parseEther, type Abi } from 'viem';

import { ABIS, DEPLOYED_MANIFESTS } from '../../src/lib/protocol/abis.ts';
import {
	ceilDiv,
	CURVE_PRESETS,
	curveSpotPricePerMillion,
	estimateCurveBuy,
	estimateCurveSell,
	explorerAddressUrl,
	formatChartPrice,
	getSelectableChains,
	INITIAL_VIRTUAL_TOKENS_MILLIONS,
	MAINNET_CHAINS,
	MIGRATION_CHAIN_ID,
	parseOptionalAddress,
	PLATFORM_TOKEN_ADDRESS,
	PROTOCOL_CONSTANTS,
	resolveDefaultChainId,
	resolveInitialExplorerChainFilter,
	robinhoodChain,
	SELECTABLE_CHAINS,
	V1_1_CURVE_PRESETS,
	V1_1_INITIAL_VIRTUAL_TOKENS_MILLIONS,
	V1_SAFEST_BASE_ADDRESS,
	v11CurveSpotPricePerMillion
} from '../../src/lib/protocol/chains.ts';
import {
	buildCanonicalCreatorUpdate,
	computeCreatorUpdateHash,
	computeHandleCommitment,
	creatorUpdateSigningMessage,
	serializeCanonicalCreatorUpdate
} from '../../src/lib/protocol/creatorUpdate.ts';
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

	it('curveSpotPricePerMillion matches CurveMathLib Y0 = 25/24 * 1B and 25x graduation ramp', () => {
		// Micro preset: v0 = 1.5 ETH, Y0 = 1041.666667M => launch price = 0.00144 ETH per 1M tokens.
		const microLaunch = curveSpotPricePerMillion(1.5, 0);
		assert.ok(Math.abs(microLaunch - 1.5 / INITIAL_VIRTUAL_TOKENS_MILLIONS) < 1e-12);
		assert.ok(Math.abs(microLaunch - 0.00144) < 1e-12);

		// Every preset reaches exact 25.00x spot multiple at its graduation target (4 * v0).
		for (const preset of CURVE_PRESETS) {
			const p0 = curveSpotPricePerMillion(preset.virtualEth, 0);
			const pGrad = curveSpotPricePerMillion(preset.virtualEth, preset.targetEth);
			assert.ok(Math.abs(pGrad / p0 - 25) < 1e-9, `expected 25x ramp for ${preset.key}`);
		}
	});

	it('formatChartPrice widens precision on tight trade spans so Y-axis ticks stay distinct', () => {
		const minP = 0.001465;
		const maxP = 0.00147;
		const span = maxP - minP;
		const low = formatChartPrice(minP, span);
		const mid = formatChartPrice(minP + span * 0.5, span);
		const high = formatChartPrice(maxP, span);
		assert.equal(new Set([low, mid, high]).size, 3);
		assert.equal(formatChartPrice(0.036, 0.036), '0.03600');
		assert.equal(formatChartPrice(0.25, 0.25), '0.2500');
	});
});

describe('v1.1 curve presets and migration config', () => {
	it('V1_1_CURVE_PRESETS set virtual ETH equal to the goal and ramp exactly 4x to graduation', () => {
		assert.deepEqual(
			V1_1_CURVE_PRESETS.map((preset) => preset.key),
			['micro', 'standard', 'deep']
		);
		assert.deepEqual(
			V1_1_CURVE_PRESETS.map((preset) => preset.virtualEth),
			[6, 12, 24]
		);
		assert.equal(V1_1_INITIAL_VIRTUAL_TOKENS_MILLIONS, 1_000);
		for (const preset of V1_1_CURVE_PRESETS) {
			assert.equal(preset.virtualEth, preset.targetEth, `virtual ETH must equal goal for ${preset.key}`);
			const launchPrice = v11CurveSpotPricePerMillion(preset.virtualEth, 0);
			const gradPrice = v11CurveSpotPricePerMillion(preset.virtualEth, preset.targetEth);
			assert.ok(Math.abs(gradPrice / launchPrice - 4) < 1e-9, `expected 4x ramp for ${preset.key}`);
		}
		// Standard preset launch price: 12 ETH virtual over 1,000M tokens.
		assert.ok(Math.abs(v11CurveSpotPricePerMillion(12, 0) - 0.012) < 1e-12);
	});

	it('exposes v1.1 protocol constants and optional migration address parsing', () => {
		assert.equal(PROTOCOL_CONSTANTS.curveSaleSharePct, 50);
		assert.equal(PROTOCOL_CONSTANTS.lpMigrationSharePct, 25);
		assert.equal(PROTOCOL_CONSTANTS.openingCurveShareBps, 2500);
		assert.equal(PROTOCOL_CONSTANTS.velocityWindowSeconds, 900);
		assert.equal(PROTOCOL_CONSTANTS.velocityMaxVolumeTokens, 25_000_000);
		assert.equal(V1_SAFEST_BASE_ADDRESS, PLATFORM_TOKEN_ADDRESS);
		assert.equal(MIGRATION_CHAIN_ID, 8453);
		assert.equal(
			parseOptionalAddress('0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D'),
			'0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D'
		);
		assert.equal(
			parseOptionalAddress('  0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d  '),
			'0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d'
		);
		assert.equal(parseOptionalAddress(''), null);
		assert.equal(parseOptionalAddress('   '), null);
		assert.equal(parseOptionalAddress('not-an-address'), null);
		assert.equal(parseOptionalAddress(undefined), null);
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

	it('handles MetaMask rejection, 4100 re-auth, multi-line viem shortMessage, and fallback errors cleanly', () => {
		assert.equal(
			decodeProtocolError({ code: 4001, message: 'User rejected the request.' }),
			'Transaction cancelled in wallet.'
		);
		assert.match(
			decodeProtocolError({
				code: 4100,
				message: 'The requested account and/or method has not been authorized by the user.'
			}),
			/re-authorization on this network/i
		);
		assert.match(
			decodeProtocolError(new Error('insufficient funds for gas * price + value')),
			/Insufficient ETH/i
		);
		assert.equal(
			decodeProtocolError({
				shortMessage:
					'The contract function "launchToken" reverted with the following reason:\nSmart account paymaster gas limit exceeded\n\nContract Call:\naddress: 0x5a01'
			}),
			'The contract function "launchToken" reverted with the following reason: Smart account paymaster gas limit exceeded'
		);
		assert.equal(
			decodeProtocolError({
				shortMessage: 'The contract function "launchToken" reverted with the following reason:',
				details: 'execution reverted: intrinsic gas too low'
			}),
			'execution reverted: intrinsic gas too low'
		);
		assert.equal(
			decodeProtocolError({ shortMessage: 'RPC node temporarily unavailable' }),
			'RPC node temporarily unavailable'
		);
		assert.equal(decodeProtocolError(null, 'Custom fallback'), 'Custom fallback');
	});
});

describe('v1 to v1.1 migration revert decoding', () => {
	const EXPECTED_MIGRATION_ERRORS: Record<string, RegExp> = {
		ExceedsEligibleBalance: /eligible v1 balance/i,
		InsufficientVaultBalance: /migration vault/i,
		BurnTransferFailed: /burn failed/i,
		ExactBurnMismatch: /exact burn amount/i,
		ClaimTransferFailed: /claimed v1\.1 tokens failed/i,
		AlreadyMigrated: /already migrated/i,
		InvalidV1Token: /not a valid v1 launch token/i,
		InvalidMigrationReserve: /reserve settings are invalid/i,
		InvalidCutoff: /cutoff time is invalid/i,
		ZeroAddress: /zero address/i
	};

	function dummyArgFor(type: string): unknown {
		if (type === 'address') return '0x0000000000000000000000000000000000000000';
		if (type === 'bool') return false;
		if (type === 'string') return '';
		if (type === 'bytes') return '0x';
		if (type.startsWith('uint') || type.startsWith('int')) return 0n;
		if (type.startsWith('bytes')) return `0x${'00'.repeat(32)}`;
		if (type.endsWith('[]')) return [];
		return '0x';
	}

	it('decodes BurnToClaimMigration and TokenFactory migration errors from raw hex', () => {
		const abis: Abi[] = [ABIS.burnToClaimMigration, ABIS.tokenFactory];
		let decoded = 0;
		for (const abi of abis) {
			for (const item of abi) {
				if (item.type !== 'error') continue;
				const matcher = EXPECTED_MIGRATION_ERRORS[item.name];
				if (!matcher) continue;
				const args = (item.inputs ?? []).map((input) => dummyArgFor(input.type));
				const encoded = encodeErrorResult({ abi, errorName: item.name, args });
				const wrapped = { message: 'execution reverted', cause: { data: encoded } };
				const human = decodeProtocolError(wrapped);
				assert.match(human, matcher, `mismatch for ${item.name}: ${human}`);
				decoded += 1;
			}
		}
		assert.ok(decoded >= 1, `expected at least one migration error in the ABIs, decoded ${decoded}`);
	});

	it('explains every migration error name embedded in RPC messages', () => {
		for (const [name, matcher] of Object.entries(EXPECTED_MIGRATION_ERRORS)) {
			const human = decodeProtocolError(new Error(`execution reverted: custom error ${name}`));
			assert.match(human, matcher, name);
		}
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

	it('resolves PUBLIC_DEFAULT_CHAIN_ID safely and exposes Robinhood explorer & manifests', () => {
		assert.equal(resolveDefaultChainId('8453'), 8453);
		assert.equal(resolveDefaultChainId('4663'), 4663);
		assert.equal(resolveDefaultChainId('84532'), 84532);
		assert.equal(resolveDefaultChainId(''), 8453);
		assert.equal(resolveDefaultChainId('999999'), 8453);
		assert.equal(resolveDefaultChainId(undefined), 8453);
		assert.equal(resolveInitialExplorerChainFilter(84532), 'all');
		assert.equal(resolveInitialExplorerChainFilter(8453), '8453');
		assert.equal(resolveInitialExplorerChainFilter(4663), '4663');
		assert.deepEqual(
			MAINNET_CHAINS.map((c) => c.id),
			[8453, 4663]
		);
		assert.deepEqual(
			getSelectableChains(8453).map((c) => c.id),
			[8453, 4663]
		);
		assert.deepEqual(
			getSelectableChains(4663).map((c) => c.id),
			[8453, 4663]
		);
		assert.deepEqual(
			getSelectableChains(31337).map((c) => c.id),
			[8453, 4663, 31337]
		);
		assert.deepEqual(
			SELECTABLE_CHAINS.map((c) => c.id),
			[8453, 4663]
		);
		assert.equal(
			robinhoodChain.blockExplorers?.default.url,
			'https://robinhoodchain.blockscout.com'
		);
		assert.equal(DEPLOYED_MANIFESTS[8453]?.chainId, 8453);
		assert.equal(DEPLOYED_MANIFESTS[4663]?.chainId, 4663);
		assert.equal(DEPLOYED_MANIFESTS[84532]?.chainId, 84532);
		assert.equal(
			DEPLOYED_MANIFESTS[8453]?.contracts.tokenFactory,
			DEPLOYED_MANIFESTS[4663]?.contracts.tokenFactory
		);
		assert.equal(
			DEPLOYED_MANIFESTS[8453]?.contracts.siblingRegistry,
			DEPLOYED_MANIFESTS[4663]?.contracts.siblingRegistry
		);
		assert.equal(
			DEPLOYED_MANIFESTS[8453]?.contracts.safeSuperHook,
			DEPLOYED_MANIFESTS[4663]?.contracts.safeSuperHook
		);
	});
});

describe('CreatorUpdateV1 commitment parity (§7.5)', () => {
	const TOKEN = '0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE';
	const EXPECTED_HASH = '0xfc4d306352e9c19ec0f7dd80094b97435c414b34c3abfe8791c99074c489004d';

	it('produces exact canonical JSON and commitment hash matching Rust updates_tests.rs', () => {
		const canonical = buildCanonicalCreatorUpdate({
			chainId: 84532,
			token: TOKEN,
			quarterIndex: 0,
			publishedAtUnix: 1798236000,
			title: '  Q1 Liquidity & Verifier Milestone  ',
			body: 'Published standalone /verify portal and Base Sepolia safety proofs.',
			channelPlatform: 'X',
			channelUrl: 'https://x.com/thesafest/status/1234567890',
			handleCommitment: '',
			privacyMode: false
		});

		const json = serializeCanonicalCreatorUpdate(canonical);
		assert.equal(
			json,
			'{"version":"1","chainId":84532,"token":"0xab2b04b4528b6a32035ed6fa2e4b59929436ddbe","quarterIndex":0,"publishedAtUnix":1798236000,"title":"Q1 Liquidity & Verifier Milestone","body":"Published standalone /verify portal and Base Sepolia safety proofs.","channelPlatform":"x","channelUrl":"https://x.com/thesafest/status/1234567890","handleCommitment":"","privacyMode":false}'
		);

		const hash = computeCreatorUpdateHash(84532, TOKEN, 0, json);
		assert.equal(hash, EXPECTED_HASH);
		assert.notEqual(computeCreatorUpdateHash(84532, TOKEN, 1, json), hash);
		assert.notEqual(computeCreatorUpdateHash(8453, TOKEN, 0, json), hash);
		assert.equal(
			creatorUpdateSigningMessage(hash),
			`TheSafe.st CreatorUpdateV1\nupdateHash: ${EXPECTED_HASH}`
		);
	});

	it('strips channelUrl in privacy mode and computes normalized handle commitments', () => {
		const commitment = computeHandleCommitment(' X ', ' @TheSafest ', 'salt-123');
		assert.equal(
			commitment,
			'0xd3b3e7ee0049b83797598349be35cbc9421543938e3daac42e0e29b8d663d035'
		);

		const privatePayload = buildCanonicalCreatorUpdate({
			chainId: 84532,
			token: TOKEN,
			quarterIndex: 1,
			publishedAtUnix: 1798236000,
			title: 'Private Milestone',
			body: 'Committed handle without exposing personal URL.',
			channelPlatform: 'x',
			channelUrl: 'https://x.com/should-be-stripped',
			handleCommitment: commitment,
			privacyMode: true
		});
		assert.equal(privatePayload.channelUrl, '');
		assert.equal(privatePayload.privacyMode, true);
		assert.equal(privatePayload.handleCommitment, commitment);
	});
});
