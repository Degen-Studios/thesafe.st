// apps/web/src/lib/protocol/onChainLaunchLoader.ts
import { zeroAddress, type Address } from 'viem';

import type { LaunchDetailResponse, LaunchRow } from '../api.ts';
import { ABIS, getChainManifests, type DeploymentManifest } from './abis.ts';
import { getPublicClient } from './chains.ts';

interface SiblingLaunchRecord {
	token: Address;
	curve: Address;
	lpAdapter: Address;
	feeDisbursement: Address;
	treasury: Address;
	boostVault: Address;
	governor: Address;
	deployer: Address;
	venue: number;
	preset: number;
	timestamp: bigint;
}

/** True when a SiblingRegistry launch record matches the queried token address. */
function isMatchingLaunch(rec: SiblingLaunchRecord | null | undefined, tokenAddr: string): boolean {
	return Boolean(
		rec &&
			rec.token &&
			rec.curve &&
			rec.token !== zeroAddress &&
			rec.curve !== zeroAddress &&
			rec.token.toLowerCase() === tokenAddr.toLowerCase()
	);
}

/**
 * Reads the launch record from every manifest on the chain (newest protocol
 * version first) and returns the first manifest whose SiblingRegistry has a
 * matching launch record, so v1.1 tokens resolve through the v1.1 factory
 * while legacy v1 tokens keep resolving through the v1 factory. Returns null
 * when no manifest on the chain knows the token.
 */
export async function fallbackLoadOnChain(
	targetChain: number,
	tokenAddr: Address
): Promise<LaunchDetailResponse | null> {
	const manifests = getChainManifests(targetChain);
	if (manifests.length === 0) return null;

	const client = getPublicClient(targetChain);

	let manifest: DeploymentManifest | null = null;
	let rec: SiblingLaunchRecord | null = null;
	for (const candidate of manifests) {
		const result = (await client.readContract({
			address: candidate.contracts.siblingRegistry,
			abi: ABIS.siblingRegistry,
			functionName: 'getLaunchByToken',
			args: [tokenAddr]
		})) as SiblingLaunchRecord | null;
		if (isMatchingLaunch(result, tokenAddr)) {
			manifest = candidate;
			rec = result;
			break;
		}
	}
	if (!manifest || !rec) return null;

	const [name, symbol, totalSupply, lockupPeriod, buyFee, sellFee, boundHook, isGraduated, ethRaised, graduationTarget, virtualEthReserve, virtualTokenReserve] =
		(await Promise.all([
			client.readContract({ address: tokenAddr, abi: ABIS.safeSuperToken, functionName: 'name' }),
			client.readContract({ address: tokenAddr, abi: ABIS.safeSuperToken, functionName: 'symbol' }),
			client.readContract({
				address: tokenAddr,
				abi: ABIS.safeSuperToken,
				functionName: 'totalSupply'
			}),
			client.readContract({
				address: tokenAddr,
				abi: ABIS.safeSuperToken,
				functionName: 'lockupPeriod'
			}),
			client.readContract({
				address: tokenAddr,
				abi: ABIS.safeSuperToken,
				functionName: 'buyCreatorFeeBps'
			}),
			client.readContract({
				address: tokenAddr,
				abi: ABIS.safeSuperToken,
				functionName: 'sellCreatorFeeBps'
			}),
			client.readContract({
				address: manifest.contracts.tokenFactory,
				abi: ABIS.tokenFactory,
				functionName: 'hook'
			}),
			client.readContract({
				address: rec.curve,
				abi: ABIS.bondingCurve,
				functionName: 'graduated'
			}),
			client.readContract({
				address: rec.curve,
				abi: ABIS.bondingCurve,
				functionName: 'ethRaised'
			}),
			client.readContract({
				address: rec.curve,
				abi: ABIS.bondingCurve,
				functionName: 'graduationTarget'
			}),
			client.readContract({
				address: rec.curve,
				abi: ABIS.bondingCurve,
				functionName: 'virtualEthReserve'
			}),
			client.readContract({
				address: rec.curve,
				abi: ABIS.bondingCurve,
				functionName: 'virtualTokenReserve'
			})
		])) as [string, string, bigint, bigint, number, number, Address, boolean, bigint, bigint, bigint, bigint];

	const launch: LaunchRow = {
		chain_id: targetChain,
		launch_id: 'on-chain-direct',
		token: rec.token,
		name,
		symbol,
		curve: rec.curve,
		lp_adapter: rec.lpAdapter,
		fdc: rec.feeDisbursement,
		treasury: rec.treasury,
		boost_vault: rec.boostVault,
		governor: rec.governor,
		deployer: rec.deployer,
		venue: Number(rec.venue),
		preset: Number(rec.preset),
		lockup_period: Number(lockupPeriod),
		buy_creator_fee_bps: Number(buyFee),
		sell_creator_fee_bps: Number(sellFee),
		graduated: isGraduated,
		graduated_at: null,
		v4_pool_id: null,
		v2_pair: null,
		eth_raised: ethRaised.toString(),
		volume_eth: '0',
		trade_count: 0,
		deployed_block: 0,
		deployed_timestamp: Number(rec.timestamp)
	};

	return {
		launch,
		externalSiblings: [],
		safety: {
			classification: 'rug_resistant_verified',
			registeredInSiblingRegistry: true,
			fixedSupplyVerified: totalSupply <= 1_000_000_000n * 10n ** 18n,
			totalSupply: totalSupply.toString(),
			lpSealed: false,
			sealedPositionId: null,
			zeroAdminFactory: boundHook !== zeroAddress,
			whaleWallBps: 100,
			maxPriceImpactBps: 300,
			t2CircuitBreakerActive: false,
			t2PausedUntil: '0',
			tradingNeverPaused: true,
			siblingRegistry: manifest.contracts.siblingRegistry,
			tokenFactory: manifest.contracts.tokenFactory
		},
		// Indexer unavailable: fill curve reserves from chain so quotes still work.
		live: {
			ethRaised: ethRaised.toString(),
			graduationTarget: graduationTarget.toString(),
			virtualEthReserve: virtualEthReserve.toString(),
			virtualTokenReserve: virtualTokenReserve.toString(),
			graduated: isGraduated,
			fdcCreatorFeeWindowBps: '0',
			fdcCreatorEthBalance: '0',
			fdcPolEthBalance: '0',
			fdcPolTokenBalance: '0',
			treasuryBalance: '0',
			treasuryLastActionTs: '0',
			boostHolderPool: '0',
			boostCreatorPool: '0',
			boostActiveQuarter: '0',
			boostActiveCreatorBps: '0',
			boostQuarterUpdates: '0',
			boostVeteranPaused: false,
			ctoCurrentOwner: zeroAddress,
			ctoPayoutAddress: zeroAddress,
			ctoPendingPayoutAddress: zeroAddress,
			ctoPendingPayoutExecuteAfter: '0',
			ctoProposalCount: '0'
		}
	};
}