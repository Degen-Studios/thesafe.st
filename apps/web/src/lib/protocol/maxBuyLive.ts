// apps/web/src/lib/protocol/maxBuyLive.ts
import type { Address } from 'viem';

import { ABIS, DEPLOYED_MANIFESTS } from './abis.ts';
import { computeMaxBuy, type MaxBuyResult } from './buyQuote.ts';
import { getPublicClient } from './chains.ts';

export interface LiveMaxBuyInput {
	chainId: number;
	token: Address;
	curve: Address;
	account: Address;
	creatorFeeBps: number;
	isGraduated: boolean;
	fallbackVirtualEth: bigint;
	fallbackVirtualToken: bigint;
}

/**
 * Reads live caps, balances, and curve reserves from the selected chain and
 * computes the largest safe buy. Throws when any read fails so callers can
 * show a neutral retry message instead of guessing.
 */
export async function readLiveMaxBuy(input: LiveMaxBuyInput): Promise<MaxBuyResult> {
	const client = getPublicClient(input.chainId);
	const read = (address: Address, abi: typeof ABIS.safeSuperToken, functionName: string, args?: unknown[]) =>
		client.readContract({ address, abi, functionName, args } as never) as Promise<bigint>;
	const tokenAbi = ABIS.safeSuperToken;
	const curveAbi = ABIS.bondingCurve;

	const curBlock = await read(input.token, tokenAbi, 'currentBlock');
	const [
		totalSupply,
		balance,
		launchTs,
		perBlockBps,
		lastBuy,
		blockVol,
		vEthOnChain,
		vTokOnChain,
		ethRaisedOnChain,
		gradTargetOnChain,
		block
	] = await Promise.all([
		read(input.token, tokenAbi, 'totalSupply'),
		read(input.token, tokenAbi, 'balanceOf', [input.account]),
		read(input.token, tokenAbi, 'launchTimestamp'),
		read(input.token, tokenAbi, 'openingPerBlockCapBps'),
		read(input.token, tokenAbi, 'lastBuyBlock', [input.account]),
		read(input.token, tokenAbi, 'blockBuyVolume', [curBlock]),
		read(input.curve, curveAbi, 'virtualEthReserve'),
		read(input.curve, curveAbi, 'virtualTokenReserve'),
		read(input.curve, curveAbi, 'ethRaised'),
		read(input.curve, curveAbi, 'graduationTarget'),
		client.getBlock({ blockTag: 'latest' })
	]);

	// Use the chain's own clock for the 15-minute opening phase.
	const now = Number(block.timestamp);
	const ts = Number(launchTs);
	const inOpening = !input.isGraduated && ts > 0 && now >= ts && now - ts < 15 * 60;
	const manifest = DEPLOYED_MANIFESTS[input.chainId];

	return computeMaxBuy({
		virtualEth: vEthOnChain > 0n ? vEthOnChain : input.fallbackVirtualEth,
		virtualToken: vTokOnChain > 0n ? vTokOnChain : input.fallbackVirtualToken,
		creatorFeeBps: input.creatorFeeBps,
		walletBalance: balance,
		totalSupply,
		inOpeningPhase: inOpening,
		openingPerBlockCapBps:
			perBlockBps > 0n ? Number(perBlockBps) : (manifest?.chainConfig.openingPerBlockCapBps ?? 0),
		blockBuyVolumeThisBlock: blockVol,
		walletBoughtThisBlock: lastBuy > 0n && lastBuy >= curBlock,
		ethRaised: ethRaisedOnChain,
		graduationTarget: gradTargetOnChain,
		marginBps: inOpening ? 50 : 100
	});
}
