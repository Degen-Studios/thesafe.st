// apps/web/src/lib/protocol/chains.ts
import {
	createPublicClient,
	defineChain,
	http,
	isAddress,
	type Address,
	type Chain,
	type Hex,
	type PublicClient
} from 'viem';
import { base, baseSepolia } from 'viem/chains';

import { MIGRATION_DEPLOYMENTS } from './abis.ts';

export const robinhoodChain = defineChain({
	id: 4663,
	name: 'Robinhood Chain',
	nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
	rpcUrls: {
		default: { http: ['https://rpc.mainnet.chain.robinhood.com'] }
	},
	blockExplorers: {
		default: { name: 'Blockscout', url: 'https://robinhoodchain.blockscout.com' }
	}
});

export const anvilLocal = defineChain({
	id: 31337,
	name: 'Anvil Local',
	nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
	rpcUrls: {
		default: { http: ['http://127.0.0.1:8545'] }
	}
});

export const MAINNET_CHAINS: readonly Chain[] = [base, robinhoodChain] as const;

export const SUPPORTED_CHAINS: readonly Chain[] = [
	base,
	robinhoodChain,
	baseSepolia,
	anvilLocal
] as const;

export function getSelectableChains(defaultChainId: number): readonly Chain[] {
	if (MAINNET_CHAINS.some((c) => c.id === defaultChainId)) {
		return MAINNET_CHAINS;
	}
	const active = SUPPORTED_CHAINS.find((c) => c.id === defaultChainId);
	return active ? [...MAINNET_CHAINS, active] : MAINNET_CHAINS;
}

export function resolveDefaultChainId(raw?: string): number {
	const parsed = raw ? Number.parseInt(raw.trim(), 10) : Number.NaN;
	if (Number.isInteger(parsed) && SUPPORTED_CHAINS.some((c) => c.id === parsed)) {
		return parsed;
	}
	return base.id;
}

/**
 * Keeps Base Sepolia staging test tokens out of the default mainnet Explorer view
 * once PUBLIC_DEFAULT_CHAIN_ID is switched to Base (8453) or Robinhood Chain (4663).
 */
export function resolveInitialExplorerChainFilter(defaultChainId: number): string {
	return defaultChainId === baseSepolia.id ? 'all' : String(defaultChainId);
}

const envForDefaultChain = (import.meta as ImportMeta & { env?: Record<string, string | undefined> })
	.env;

export const DEFAULT_CHAIN_ID: number = resolveDefaultChainId(
	envForDefaultChain?.PUBLIC_DEFAULT_CHAIN_ID
);

export const SELECTABLE_CHAINS: readonly Chain[] = getSelectableChains(DEFAULT_CHAIN_ID);

export function getChainById(chainId: number): Chain {
	const found = SUPPORTED_CHAINS.find((c) => c.id === chainId);
	return found ?? base;
}

export interface CurvePreset {
	readonly key: string;
	readonly label: string;
	readonly preset: 0 | 1 | 2;
	readonly virtualEth: number;
	readonly targetEth: number;
	readonly summary: string;
}

export const CURVE_PRESETS: readonly CurvePreset[] = [
	{
		key: 'micro',
		label: 'Micro',
		preset: 0,
		virtualEth: 1.5,
		targetEth: 6,
		summary: '1.5 ETH virtual / 6 ETH graduation'
	},
	{
		key: 'standard',
		label: 'Standard',
		preset: 1,
		virtualEth: 3,
		targetEth: 12,
		summary: '3 ETH virtual / 12 ETH graduation (default)'
	},
	{
		key: 'deep',
		label: 'Deep',
		preset: 2,
		virtualEth: 6,
		targetEth: 24,
		summary: '6 ETH virtual / 24 ETH graduation'
	}
] as const;

/**
 * v1.1 curve presets: virtual ETH equals the graduation goal, so the spot
 * price ramps exactly 4x from launch to graduation (virtualToken is a flat
 * 1,000M instead of the v1 25/24 reserve).
 */
export const V1_1_CURVE_PRESETS: readonly CurvePreset[] = [
	{
		key: 'micro',
		label: 'Micro',
		preset: 0,
		virtualEth: 6,
		targetEth: 6,
		summary: '6 ETH goal (smaller launch, 4x price ramp to graduation)'
	},
	{
		key: 'standard',
		label: 'Standard',
		preset: 1,
		virtualEth: 12,
		targetEth: 12,
		summary: '12 ETH goal (recommended default, 4x price ramp to graduation)'
	},
	{
		key: 'deep',
		label: 'Deep',
		preset: 2,
		virtualEth: 24,
		targetEth: 24,
		summary: '24 ETH goal (larger launch, 4x price ramp to graduation)'
	}
] as const;

/**
 * Genesis platform token ($SAFEST), deployed at the same CREATE2 address on
 * Base (8453) and Robinhood Chain (4663). Permanently pinned on Explore.
 */
export const PLATFORM_TOKEN_ADDRESS = '0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D';
export const PLATFORM_TOKEN_CHAIN_IDS: readonly number[] = [8453, 4663];

/**
 * v1 to v1.1 migration configuration. The v1.1 launch reads the original
 * $SAFEST from Base (8453) so burn-to-claim migration can verify supply.
 * Env overrides take precedence; otherwise fall back to the checked-in
 * migration deployment manifest (safest-v1.1-migration-<chainId>.json).
 */
export const V1_SAFEST_BASE_ADDRESS: Address = PLATFORM_TOKEN_ADDRESS;
export const MIGRATION_CHAIN_ID = 8453;

/** Parses an optional env address, returning null for missing or invalid input. */
export function parseOptionalAddress(raw?: string): Address | null {
	if (!raw) return null;
	const trimmed = raw.trim();
	if (!trimmed) return null;
	return isAddress(trimmed) ? trimmed : null;
}

const migrationDeployment = MIGRATION_DEPLOYMENTS[MIGRATION_CHAIN_ID];

export const V11_MIGRATION_VAULT_ADDRESS: Address | null =
	parseOptionalAddress(envForDefaultChain?.PUBLIC_V11_MIGRATION_VAULT) ??
	migrationDeployment?.migrationVault ??
	null;
export const V11_SAFEST_TOKEN_ADDRESS: Address | null =
	parseOptionalAddress(envForDefaultChain?.PUBLIC_V11_SAFEST_TOKEN) ??
	migrationDeployment?.v11Token ??
	null;

/** Known $SAFEST suite addresses per chain, for the Explore fallback card only. */
export const PLATFORM_TOKEN_DEPLOYMENTS: Readonly<
	Record<
		number,
		{
			launchId: string;
			curve: string;
			lpAdapter: string;
			fdc: string;
			treasury: string;
			boostVault: string;
			governor: string;
			deployer: string;
			deployedTimestamp: number;
		}
	>
> = {
	8453: {
		launchId: '0xac7ec124985f65fe915e7566d1eb07f3bbbb508c5827b19f5e0039380c2c3ce6',
		curve: '0x17fbbf87b6025f002e45c524704878fb84863ee6',
		lpAdapter: '0x50b20a8a64ae744e0a163044b4ecc064dd3d3a72',
		fdc: '0x7bc7a3240109ad4e71773a3a06ba37e8c364de56',
		treasury: '0x17a31a2222e586b8783e433c076742dab12aa7a0',
		boostVault: '0xe37d422f2047f510b8bedac45f9133026f4ac462',
		governor: '0x7670eb994af7d797b09dc5e0b4cc8cbbe54f0cf8',
		deployer: '0xc5f626037d2ce544fb9304c29f675f2605138731',
		deployedTimestamp: 1798333816
	},
	4663: {
		launchId: '0xac7ec124985f65fe915e7566d1eb07f3bbbb508c5827b19f5e0039380c2c3ce6',
		curve: '0x17fbbf87b6025f002e45c524704878fb84863ee6',
		lpAdapter: '0x50b20a8a64ae744e0a163044b4ecc064dd3d3a72',
		fdc: '0x7bc7a3240109ad4e71773a3a06ba37e8c364de56',
		treasury: '0x17a31a2222e586b8783e433c076742dab12aa7a0',
		boostVault: '0xe37d422f2047f510b8bedac45f9133026f4ac462',
		governor: '0x7670eb994af7d797b09dc5e0b4cc8cbbe54f0cf8',
		deployer: '0xc5f626037d2ce544fb9304c29f675f2605138731',
		deployedTimestamp: 1798336226
	}
};

export const PROTOCOL_CONSTANTS = {
	totalSupply: 1_000_000_000n * 10n ** 18n,
	bpsDenominator: 10_000n,
	platformFeeBps: 20n,
	liquidityFeeBps: 30n,
	holderBoostFeeBps: 10n,
	burnFeeBps: 30n,
	minLockupDays: 3,
	maxLockupDays: 14,
	defaultLockupDays: 7,
	maxCreatorFeeBps: 200,
	defaultCreatorFeeBps: 100,
	minTradeEth: 0.0001,
	minTradeWei: 100_000_000_000_000n,
	maxPriceImpactBps: 300,
	whaleWallBps: 100,
	openingMaxWalletBps: 50,
	openingMaxTxBps: 25,
	// v1.1 curve split and velocity guards
	curveSaleSharePct: 50,
	lpMigrationSharePct: 25,
	openingCurveShareBps: 2500,
	velocityWindowSeconds: 900,
	velocityMaxVolumeTokens: 25_000_000
} as const;

const publicClientCache = new Map<number, PublicClient>();

export function getPublicClient(chainId: number): PublicClient {
	const cached = publicClientCache.get(chainId);
	if (cached) return cached;

	const chain = getChainById(chainId);
	const env = (import.meta as ImportMeta & { env?: Record<string, string | undefined> }).env;
	const rpcOverride =
		chainId === 84532
			? env?.PUBLIC_BASE_SEPOLIA_RPC_URL
			: chainId === 8453
				? env?.PUBLIC_BASE_MAINNET_RPC_URL
				: chainId === 4663
					? env?.PUBLIC_ROBINHOOD_RPC_URL
					: undefined;

	const client = createPublicClient({
		chain,
		transport: http(rpcOverride || undefined)
	});
	publicClientCache.set(chainId, client);
	return client;
}

const WEI = 10n ** 18n;

export function parseBigIntSafe(value: string | number | bigint | null | undefined): bigint {
	if (typeof value === 'bigint') return value;
	if (typeof value === 'number') return BigInt(Math.trunc(value));
	if (!value) return 0n;
	const trimmed = value.trim();
	try {
		const sci = /^(-?)(\d+)(?:\.(\d+))?[eE]([+-]?\d+)$/.exec(trimmed);
		if (sci) {
			const sign = sci[1];
			const whole = sci[2];
			const frac = sci[3] ?? '';
			const exp = Number.parseInt(sci[4], 10);
			const digits = whole + frac;
			const shift = exp - frac.length;
			if (shift >= 0) return BigInt(`${sign}${digits}${'0'.repeat(shift)}`);
			const cut = digits.length + shift;
			return cut > 0 ? BigInt(`${sign}${digits.slice(0, cut)}`) : 0n;
		}
		return BigInt(trimmed.split('.')[0]);
	} catch {
		return 0n;
	}
}

export function formatEth(weiInput: bigint | string | null | undefined, decimals = 4): string {
	const wei = parseBigIntSafe(weiInput);
	const negative = wei < 0n;
	const abs = negative ? -wei : wei;
	const whole = abs / WEI;
	const frac = abs % WEI;
	let fracStr = frac.toString().padStart(18, '0').slice(0, decimals).replace(/0+$/, '');
	const sign = negative ? '-' : '';
	return fracStr.length > 0 ? `${sign}${whole}.${fracStr}` : `${sign}${whole}`;
}

export function formatToken(weiInput: bigint | string | null | undefined): string {
	const wei = parseBigIntSafe(weiInput);
	const whole = Number(wei / WEI);
	if (whole >= 1_000_000) return `${(whole / 1_000_000).toFixed(2)}M`;
	if (whole >= 1_000) return `${(whole / 1_000).toFixed(2)}K`;
	return formatEth(wei, 2);
}

export function shortenAddress(addr: string | null | undefined, leading = 6, trailing = 4): string {
	if (!addr) return '';
	if (addr.length <= leading + trailing + 2) return addr;
	return `${addr.slice(0, leading)}...${addr.slice(-trailing)}`;
}

const EXPLORER_URLS: Record<number, string> = {
	[baseSepolia.id]: 'https://sepolia.basescan.org',
	[base.id]: 'https://basescan.org',
	[robinhoodChain.id]: 'https://robinhoodchain.blockscout.com'
};

export function explorerAddressUrl(chainId: number, addr: string): string | null {
	const root = EXPLORER_URLS[chainId];
	return root ? `${root}/address/${addr}` : null;
}

export function explorerTxUrl(chainId: number, txHash: Hex | string): string | null {
	const root = EXPLORER_URLS[chainId];
	return root ? `${root}/tx/${txHash}` : null;
}

export interface CurveTradeEstimate {
	readonly outputWei: bigint;
	readonly priceImpactBps: number;
	readonly exceedsImpactCap: boolean;
}

/**
 * Ceiling division matching OpenZeppelin Math.ceilDiv, with a zero guard so
 * callers can pass a zero numerator without branching at every site.
 */
export function ceilDiv(a: bigint, b: bigint): bigint {
	return a === 0n ? 0n : (a - 1n) / b + 1n;
}

/**
 * Estimates bonding curve buy output net of frozen ETH fees (platform 20 + POL 30 + boost 10 + creator)
 * and the 30 bps direct token burn, plus the exact constant-product spot price impact in basis points.
 * Mirrors CurveMathLib.quoteBuy: k is taken from current reserves and the post-trade token
 * reserve is ceilDiv(k, X + dX), rounding tokens out in the protocol's favor.
 */
export function estimateCurveBuy(
	ethInWei: bigint,
	virtualEth: bigint,
	virtualToken: bigint,
	buyCreatorFeeBps: number
): CurveTradeEstimate {
	if (ethInWei <= 0n || virtualEth <= 0n || virtualToken <= 0n) {
		return { outputWei: 0n, priceImpactBps: 0, exceedsImpactCap: false };
	}
	const totalEthFeeBps =
		PROTOCOL_CONSTANTS.platformFeeBps +
		PROTOCOL_CONSTANTS.liquidityFeeBps +
		PROTOCOL_CONSTANTS.holderBoostFeeBps +
		BigInt(buyCreatorFeeBps);
	const netEth =
		(ethInWei * (PROTOCOL_CONSTANTS.bpsDenominator - totalEthFeeBps)) /
		PROTOCOL_CONSTANTS.bpsDenominator;
	const k = virtualEth * virtualToken;
	const newVirtualEth = virtualEth + netEth;
	const newVirtualToken = ceilDiv(k, newVirtualEth);
	const grossTokens = newVirtualToken < virtualToken ? virtualToken - newVirtualToken : 0n;
	const netTokens =
		(grossTokens * (PROTOCOL_CONSTANTS.bpsDenominator - PROTOCOL_CONSTANTS.burnFeeBps)) /
		PROTOCOL_CONSTANTS.bpsDenominator;
	const impactNum = newVirtualEth * virtualToken - virtualEth * newVirtualToken;
	const impactBps =
		newVirtualToken > 0n && impactNum > 0n
			? Number((impactNum * PROTOCOL_CONSTANTS.bpsDenominator) / (virtualEth * newVirtualToken))
			: 0;
	return {
		outputWei: netTokens,
		priceImpactBps: impactBps,
		exceedsImpactCap: impactBps > PROTOCOL_CONSTANTS.maxPriceImpactBps
	};
}

/**
 * Estimates bonding curve sell ETH output net of the 30 bps direct token burn and frozen ETH fees,
 * plus the exact constant-product spot price impact in basis points.
 * Mirrors CurveMathLib.quoteSell: the post-trade ETH reserve is ceilDiv(k, Y + dY),
 * rounding ETH out in the protocol's favor.
 */
export function estimateCurveSell(
	tokensInWei: bigint,
	virtualEth: bigint,
	virtualToken: bigint,
	sellCreatorFeeBps: number
): CurveTradeEstimate {
	if (tokensInWei <= 0n || virtualEth <= 0n || virtualToken <= 0n) {
		return { outputWei: 0n, priceImpactBps: 0, exceedsImpactCap: false };
	}
	const netTokens =
		(tokensInWei * (PROTOCOL_CONSTANTS.bpsDenominator - PROTOCOL_CONSTANTS.burnFeeBps)) /
		PROTOCOL_CONSTANTS.bpsDenominator;
	const k = virtualEth * virtualToken;
	const newVirtualToken = virtualToken + netTokens;
	const newVirtualEth = ceilDiv(k, newVirtualToken);
	const grossEth = newVirtualEth < virtualEth ? virtualEth - newVirtualEth : 0n;
	const totalEthFeeBps =
		PROTOCOL_CONSTANTS.platformFeeBps +
		PROTOCOL_CONSTANTS.liquidityFeeBps +
		PROTOCOL_CONSTANTS.holderBoostFeeBps +
		BigInt(sellCreatorFeeBps);
	const netEth =
		(grossEth * (PROTOCOL_CONSTANTS.bpsDenominator - totalEthFeeBps)) /
		PROTOCOL_CONSTANTS.bpsDenominator;
	const impactNum = virtualEth * newVirtualToken - newVirtualEth * virtualToken;
	const impactBps =
		newVirtualToken > 0n && impactNum > 0n
			? Number((impactNum * PROTOCOL_CONSTANTS.bpsDenominator) / (virtualEth * newVirtualToken))
			: 0;
	return {
		outputWei: netEth,
		priceImpactBps: impactBps,
		exceedsImpactCap: impactBps > PROTOCOL_CONSTANTS.maxPriceImpactBps
	};
}

export function venueLabel(venue: number): string {
	return venue === 0 ? 'Uniswap V4' : 'Uniswap V2';
}

export function presetLabel(preset: number): string {
	return CURVE_PRESETS[preset]?.label ?? 'Standard';
}

/**
 * Initial virtual token reserve in millions, matching CurveMathLib.initialVirtualTokens():
 * ySale (5/6) + yLp (1/6) + yPad (1/24) = (25/24) * 1,000M = 1,041.666667M tokens.
 */
export const INITIAL_VIRTUAL_TOKENS_MILLIONS = (1000 * 25) / 24;

/**
 * Exact constant-product bonding curve spot price in ETH per 1M tokens:
 * P(e) = (v0 + e)^2 / (v0 * INITIAL_VIRTUAL_TOKENS_MILLIONS).
 * At e = 0 this equals the initial virtualEth / virtualToken ratio (1.00x);
 * at graduation (e = 4 * v0) this reaches exactly 25.00x.
 */
export function curveSpotPricePerMillion(virtualEth: number, raisedEth: number): number {
	if (!Number.isFinite(virtualEth) || virtualEth <= 0) return 0;
	const totalEth = virtualEth + Math.max(0, Number.isFinite(raisedEth) ? raisedEth : 0);
	return (totalEth * totalEth) / (virtualEth * INITIAL_VIRTUAL_TOKENS_MILLIONS);
}

/**
 * Initial virtual token reserve for v1.1 launches: a flat 1,000M tokens,
 * matching the v1.1 CurveMathLib initialVirtualTokens().
 */
export const V1_1_INITIAL_VIRTUAL_TOKENS_MILLIONS = 1_000;

/**
 * Exact v1.1 constant-product spot price in ETH per 1M tokens:
 * P(e) = (v0 + e)^2 / (v0 * V1_1_INITIAL_VIRTUAL_TOKENS_MILLIONS).
 * Because virtual ETH equals the graduation goal, the price ramps exactly 4x
 * from launch (e = 0) to graduation (e = v0).
 */
export function v11CurveSpotPricePerMillion(virtualEth: number, ethRaised: number): number {
	const x = virtualEth + ethRaised;
	return (x * x) / (virtualEth * V1_1_INITIAL_VIRTUAL_TOKENS_MILLIONS);
}

/**
 * Formats ETH-per-1M chart labels, widening decimal precision automatically when the
 * visible tick span is narrow so adjacent Y-axis labels stay distinct.
 */
export function formatChartPrice(val: number, tickSpan?: number): string {
	if (!Number.isFinite(val) || val <= 0) return '0';
	let decimals = val >= 0.1 ? 4 : val >= 0.001 ? 5 : 6;
	if (tickSpan !== undefined && Number.isFinite(tickSpan) && tickSpan > 0) {
		const step = tickSpan / 2;
		if (step < 1e-4) {
			const needed = Math.ceil(-Math.log10(step));
			decimals = Math.min(7, Math.max(decimals, needed));
		}
	}
	return val.toFixed(decimals);
}
