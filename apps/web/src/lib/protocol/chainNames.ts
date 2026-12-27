// apps/web/src/lib/protocol/chainNames.ts
import { SUPPORTED_CHAINS } from './chains.ts';

const CHAIN_NAME_BY_ID: ReadonlyMap<number, string> = new Map(
	SUPPORTED_CHAINS.map((chain) => [chain.id, chain.name])
);

/**
 * Human-readable name for a chain id. Accepts numbers or numeric strings;
 * unknown ids render as "Chain <id>" and invalid input as "Unknown chain".
 */
export function chainName(chainId: number | string | null | undefined): string {
	let normalized: number | null = null;
	if (typeof chainId === 'number') {
		normalized = Number.isInteger(chainId) ? chainId : null;
	} else if (typeof chainId === 'string') {
		const trimmed = chainId.trim();
		if (/^\d+$/.test(trimmed)) {
			normalized = Number.parseInt(trimmed, 10);
		}
	}
	if (normalized === null) return 'Unknown chain';
	return CHAIN_NAME_BY_ID.get(normalized) ?? `Chain ${normalized}`;
}