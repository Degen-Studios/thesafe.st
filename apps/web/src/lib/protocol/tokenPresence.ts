// apps/web/src/lib/protocol/tokenPresence.ts
import { type Address } from 'viem';

import { ABIS, DEPLOYED_MANIFESTS } from './abis.ts';
import { getPublicClient } from './chains.ts';

export type PresenceState = 'official' | 'not_deployed' | 'unofficial' | 'unverified';

/**
 * Pure classification of on-chain registration signals into a presence state.
 * - registered: the SiblingRegistry has a launch record for this token;
 * - hasCode: the token address holds deployed bytecode.
 */
export function classifyPresence(input: {
	registered: boolean | null;
	hasCode: boolean | null;
	apiClassification?: string | null;
}): PresenceState {
	if (input.registered === true) return 'official';
	if (input.registered === false && input.hasCode === true) return 'unofficial';
	if (input.registered === false && input.hasCode === false) return 'not_deployed';
	return 'unverified';
}

/**
 * Checks a token address on a single chain against the SiblingRegistry launch
 * records and the deployed bytecode. Any RPC or read failure yields
 * 'unverified' so callers never treat a transient error as absence.
 */
export async function checkTokenPresence(
	chainId: number,
	address: string
): Promise<PresenceState> {
	const manifest = DEPLOYED_MANIFESTS[chainId];
	if (!manifest) return 'not_deployed';

	try {
		const client = getPublicClient(chainId);
		const [launch, code] = await Promise.all([
			client.readContract({
				address: manifest.contracts.siblingRegistry as Address,
				abi: ABIS.siblingRegistry,
				functionName: 'getLaunchByToken',
				args: [address as Address]
			}),
			client.getCode({ address: address as Address })
		]);

		const launchToken = (launch as { token?: string } | undefined)?.token;
		const registered =
			typeof launchToken === 'string' &&
			launchToken !== '0x0000000000000000000000000000000000000000' &&
			launchToken.toLowerCase() === address.toLowerCase();
		const hasCode = typeof code === 'string' && code !== '0x';

		return classifyPresence({ registered, hasCode });
	} catch {
		return 'unverified';
	}
}

/**
 * Returns the chain ids where the token is registered as official,
 * evaluated concurrently across the provided chains.
 */
export async function findOfficialChains(
	address: string,
	chainIds: readonly number[]
): Promise<number[]> {
	const results = await Promise.all(
		chainIds.map(async (chainId) => ({
			chainId,
			state: await checkTokenPresence(chainId, address)
		}))
	);
	return results.filter((r) => r.state === 'official').map((r) => r.chainId);
}