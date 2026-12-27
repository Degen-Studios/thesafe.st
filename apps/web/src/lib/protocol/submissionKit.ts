// apps/web/src/lib/protocol/submissionKit.ts
import { getAddress } from 'viem';

/**
 * Pure, admin-free helpers that build copyable token-info submission fields
 * for GeckoTerminal, Basescan, and Blockscout. This module never touches the
 * DOM and never submits any form: it only produces text the user can copy by
 * hand into each explorer or data site.
 */

export interface SubmissionField {
	readonly label: string;
	readonly value: string;
	readonly hint?: string;
}

export interface SubmissionPlatformKit {
	readonly platform: string;
	readonly url: string | null;
	readonly note: string;
	readonly fields: readonly SubmissionField[];
}

export interface SubmissionKitInput {
	readonly chainId: number;
	readonly tokenAddress: string;
	readonly name: string;
	readonly symbol: string;
	readonly description?: string;
	readonly website?: string;
	readonly logoUrl?: string;
	readonly xUrl?: string;
	readonly telegramUrl?: string;
	readonly discordUrl?: string;
	readonly farcasterUrl?: string;
	readonly githubUrl?: string;
}

const GECKO_TERMINAL_BASE = 'https://www.geckoterminal.com';
const GECKO_TERMINAL_NETWORKS: Record<number, string> = {
	8453: 'base'
};

const BASESCAN_ROOTS: Record<number, string> = {
	8453: 'https://basescan.org',
	84532: 'https://sepolia.basescan.org'
};

const BLOCKSCOUT_ROOTS: Record<number, string> = {
	4663: 'https://robinhoodchain.blockscout.com'
};

/** EIP-55 checksums an address, falling back to the trimmed input on failure. */
function checksumAddress(raw: string): string {
	const trimmed = raw.trim();
	try {
		return getAddress(trimmed);
	} catch {
		return trimmed;
	}
}

/**
 * Builds one copyable field kit per platform. All values are plain strings;
 * the user copies them manually, nothing is submitted automatically.
 */
export function buildSubmissionKit(input: SubmissionKitInput): SubmissionPlatformKit[] {
	const address = checksumAddress(input.tokenAddress);
	const name = input.name.trim();
	const symbol = input.symbol.trim();
	const description = (input.description ?? '').trim();
	const website = (input.website ?? '').trim();
	const logoUrl = (input.logoUrl ?? '').trim();
	const xUrl = (input.xUrl ?? '').trim();
	const telegramUrl = (input.telegramUrl ?? '').trim();
	const discordUrl = (input.discordUrl ?? '').trim();
	const farcasterUrl = (input.farcasterUrl ?? '').trim();
	const githubUrl = (input.githubUrl ?? '').trim();

	const identity: SubmissionField[] = [
		{ label: 'Token address', value: address, hint: 'Checksummed contract address, copy exactly.' },
		{ label: 'Name', value: name },
		{ label: 'Symbol', value: symbol }
	];

	const extra: SubmissionField[] = [];
	if (description) extra.push({ label: 'Description', value: description });
	if (website) extra.push({ label: 'Website', value: website });
	if (logoUrl) extra.push({ label: 'Logo URL', value: logoUrl });
	if (xUrl) extra.push({ label: 'X (Twitter)', value: xUrl });
	if (telegramUrl) extra.push({ label: 'Telegram', value: telegramUrl });
	if (discordUrl) extra.push({ label: 'Discord', value: discordUrl });
	if (farcasterUrl) extra.push({ label: 'Farcaster', value: farcasterUrl });
	if (githubUrl) extra.push({ label: 'GitHub', value: githubUrl });

	const geckoNetwork = GECKO_TERMINAL_NETWORKS[input.chainId];
	const basescanRoot = BASESCAN_ROOTS[input.chainId];
	const blockscoutRoot = BLOCKSCOUT_ROOTS[input.chainId];

	return [
		{
			platform: 'GeckoTerminal',
			url: geckoNetwork ? `${GECKO_TERMINAL_BASE}/${geckoNetwork}` : null,
			note: 'Open the token page, choose "Update token info", then copy each field below.',
			fields: [...identity, ...extra]
		},
		{
			platform: 'Basescan',
			url: basescanRoot ? `${basescanRoot}/token/${address}` : null,
			note: 'Use the token update flow on the token page, or request an update from Basescan support.',
			fields: [...identity, ...extra]
		},
		{
			platform: 'Blockscout',
			url: blockscoutRoot ? `${blockscoutRoot}/token/${address}` : null,
			note: 'Update token info from the token page, or submit the details through the Blockscout token info form.',
			fields: [...identity, ...extra]
		}
	];
}

/** Renders one platform kit as plain text ready for clipboard copy. */
export function formatSubmissionKitPlainText(kit: SubmissionPlatformKit): string {
	const lines: string[] = [kit.platform];
	if (kit.url) lines.push(`URL: ${kit.url}`);
	lines.push(`Note: ${kit.note}`);
	for (const field of kit.fields) {
		lines.push(`${field.label}: ${field.value}`);
	}
	return lines.join('\n');
}