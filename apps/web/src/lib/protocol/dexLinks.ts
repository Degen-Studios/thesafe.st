// apps/web/src/lib/protocol/dexLinks.ts
import { zeroAddress } from 'viem';

import { explorerAddressUrl } from './chains.ts';

const UNISWAP_CHAIN_SLUGS: Record<number, string> = {
	8453: 'base',
	84532: 'base_sepolia'
};

const EXPLORER_ROOTS: Record<number, string> = {
	8453: 'https://basescan.org',
	84532: 'https://sepolia.basescan.org',
	4663: 'https://robinhoodchain.blockscout.com'
};

/**
 * Builds the canonical post-graduation DEX swap URL for an admitted chain.
 * Base (8453) and Base Sepolia (84532) deep-link directly to Uniswap;
 * Robinhood Chain (4663) links to its Blockscout token view.
 */
export function buildUniswapSwapUrl(chainId: number, tokenAddress: string): string | null {
	const cleanToken = tokenAddress.trim();
	if (!cleanToken) return null;

	const slug = UNISWAP_CHAIN_SLUGS[chainId];
	if (slug) {
		const params = new URLSearchParams({
			chain: slug,
			inputCurrency: 'NATIVE',
			outputCurrency: cleanToken
		});
		return `https://app.uniswap.org/swap?${params.toString()}`;
	}

	if (chainId === 4663) {
		return `https://robinhoodchain.blockscout.com/token/${cleanToken}`;
	}

	return null;
}

export function dexSwapCtaLabel(chainId: number): string {
	if (chainId === 4663) return 'Open on Robinhood Explorer';
	if (UNISWAP_CHAIN_SLUGS[chainId]) return 'Trade on Uniswap';
	return 'View Graduated Pool';
}

export function buildSealedPoolExplorerUrl(
	chainId: number,
	opts: {
		venue: number;
		lpAdapter: string;
		v2Pair?: string | null;
		sealedPositionId?: string | null;
		positionManager?: string | null;
	}
): string | null {
	const root = EXPLORER_ROOTS[chainId];
	if (!root) return null;

	if (opts.venue === 1 && opts.v2Pair && opts.v2Pair !== zeroAddress) {
		return `${root}/address/${opts.v2Pair}`;
	}

	if (
		opts.venue === 0 &&
		opts.sealedPositionId &&
		opts.sealedPositionId !== '0' &&
		opts.positionManager &&
		opts.positionManager !== zeroAddress
	) {
		return `${root}/nft/${opts.positionManager}/${opts.sealedPositionId}`;
	}

	return explorerAddressUrl(chainId, opts.lpAdapter);
}
