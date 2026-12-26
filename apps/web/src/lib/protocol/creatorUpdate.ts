// apps/web/src/lib/protocol/creatorUpdate.ts
import { encodeAbiParameters, keccak256, stringToBytes, type Address, type Hex } from 'viem';

export const CREATOR_UPDATE_DOMAIN = 'TheSafestCreatorUpdateV1';

export const ALLOWED_UPDATE_PLATFORMS = [
	{ value: '', label: 'None (On-Chain Note Only)' },
	{ value: 'x', label: 'X (Twitter)' },
	{ value: 'farcaster', label: 'Farcaster' },
	{ value: 'telegram', label: 'Telegram' },
	{ value: 'github', label: 'GitHub' },
	{ value: 'website', label: 'Project Website' }
] as const;

export interface CanonicalCreatorUpdateV1 {
	version: '1';
	chainId: number;
	token: string;
	quarterIndex: number;
	publishedAtUnix: number;
	title: string;
	body: string;
	channelPlatform: string;
	channelUrl: string;
	handleCommitment: string;
	privacyMode: boolean;
}

export interface CreatorUpdateDraft {
	chainId: number;
	token: Address;
	quarterIndex: number;
	publishedAtUnix: number;
	title: string;
	body: string;
	channelPlatform?: string;
	channelUrl?: string;
	handleCommitment?: string;
	privacyMode?: boolean;
}

/**
 * Computes privacy-preserving handleCommitment = keccak256(platform + "|" + handle + "|" + salt)
 * so creators can prove social channel continuity without publishing a personal URL.
 */
export function computeHandleCommitment(platform: string, handle: string, salt: string): Hex {
	const normalized = `${platform.trim().toLowerCase()}|${handle.trim().toLowerCase()}|${salt.trim()}`;
	return keccak256(stringToBytes(normalized));
}

/**
 * Builds the fixed-key-order canonical CreatorUpdateV1 payload matching Rust serde_json output.
 */
export function buildCanonicalCreatorUpdate(draft: CreatorUpdateDraft): CanonicalCreatorUpdateV1 {
	const privacyMode = Boolean(draft.privacyMode);
	return {
		version: '1',
		chainId: draft.chainId,
		token: draft.token.toLowerCase(),
		quarterIndex: draft.quarterIndex,
		publishedAtUnix: draft.publishedAtUnix,
		title: draft.title.trim(),
		body: draft.body.trim(),
		channelPlatform: (draft.channelPlatform ?? '').trim().toLowerCase(),
		channelUrl: privacyMode ? '' : (draft.channelUrl ?? '').trim(),
		handleCommitment: (draft.handleCommitment ?? '').trim().toLowerCase(),
		privacyMode
	};
}

/**
 * Serializes CanonicalCreatorUpdateV1 with exact deterministic field order matching Rust.
 */
export function serializeCanonicalCreatorUpdate(payload: CanonicalCreatorUpdateV1): string {
	return JSON.stringify({
		version: payload.version,
		chainId: payload.chainId,
		token: payload.token,
		quarterIndex: payload.quarterIndex,
		publishedAtUnix: payload.publishedAtUnix,
		title: payload.title,
		body: payload.body,
		channelPlatform: payload.channelPlatform,
		channelUrl: payload.channelUrl,
		handleCommitment: payload.handleCommitment,
		privacyMode: payload.privacyMode
	});
}

/**
 * Computes BoostVault.postUpdate(bytes32) commitment hash matching Whitepaper section 7.5:
 * keccak256(abi.encode(keccak256("TheSafestCreatorUpdateV1"), uint256(chainId), address(token),
 * uint256(quarterIndex), keccak256(canonicalJsonBytes))).
 */
export function computeCreatorUpdateHash(
	chainId: number,
	token: Address,
	quarterIndex: number,
	canonicalJson: string
): Hex {
	const domainHash = keccak256(stringToBytes(CREATOR_UPDATE_DOMAIN));
	const jsonHash = keccak256(stringToBytes(canonicalJson));
	const encoded = encodeAbiParameters(
		[
			{ type: 'bytes32' },
			{ type: 'uint256' },
			{ type: 'address' },
			{ type: 'uint256' },
			{ type: 'bytes32' }
		],
		[domainHash, BigInt(chainId), token, BigInt(quarterIndex), jsonHash]
	);
	return keccak256(encoded);
}

/**
 * Human-readable EIP-191 personal_sign message attested by the creator wallet.
 */
export function creatorUpdateSigningMessage(updateHash: Hex): string {
	return `TheSafe.st CreatorUpdateV1\nupdateHash: ${updateHash.toLowerCase()}`;
}
