// apps/web/src/lib/protocol/tokenMetadata.ts

/** Maximum raw logo upload size: 2 MiB. */
export const MAX_LOGO_RAW_BYTES = 2 * 1024 * 1024;

/** Logo formats accepted by the metadata upload endpoint. */
export const ALLOWED_LOGO_MIME_TYPES = ['image/png', 'image/jpeg', 'image/webp'] as const;

export interface TokenMetadataSigningInput {
	readonly chainId: number;
	readonly token: string;
	readonly logoSha256: string;
	readonly website: string;
	readonly xUrl: string;
	readonly telegramUrl: string;
	readonly discordUrl: string;
	readonly farcasterUrl: string;
	readonly githubUrl: string;
	readonly description: string;
}

/**
 * Human-readable signing message attested by the launcher wallet. The exact
 * newline-joined layout must match the TokenMetadataV1 verification in the API.
 */
export function tokenMetadataSigningMessage(input: TokenMetadataSigningInput): string {
	return [
		'TheSafe.st TokenMetadataV1',
		`chainId: ${input.chainId}`,
		`token: ${input.token.toLowerCase()}`,
		`logoSha256: ${input.logoSha256.toLowerCase()}`,
		`website: ${input.website}`,
		`xUrl: ${input.xUrl}`,
		`telegramUrl: ${input.telegramUrl}`,
		`discordUrl: ${input.discordUrl}`,
		`farcasterUrl: ${input.farcasterUrl}`,
		`githubUrl: ${input.githubUrl}`,
		`description: ${input.description}`
	].join('\n');
}

/** SHA-256 of raw bytes as a 64-char lowercase hex string (matching Rust hex::encode). */
export async function sha256Hex(bytes: Uint8Array): Promise<string> {
	// Copy into a plain ArrayBuffer-backed view so WebCrypto accepts any input.
	const digest = await globalThis.crypto.subtle.digest('SHA-256', new Uint8Array(bytes));
	return Array.from(new Uint8Array(digest))
		.map((b) => b.toString(16).padStart(2, '0'))
		.join('');
}

/**
 * Base64-encodes raw bytes in 32 KiB chunks so large logos never blow the
 * argument limit of String.fromCharCode. Uses Buffer on Node, btoa in browsers.
 */
export function bytesToBase64(bytes: Uint8Array): string {
	const chunkSize = 0x8000;
	let binary = '';
	for (let i = 0; i < bytes.length; i += chunkSize) {
		binary += String.fromCharCode(...bytes.subarray(i, i + chunkSize));
	}
	const nodeBuffer = (
		globalThis as {
			Buffer?: { from(input: Uint8Array): { toString(encoding: string): string } };
		}
	).Buffer;
	if (nodeBuffer) return nodeBuffer.from(bytes).toString('base64');
	return btoa(binary);
}

/**
 * Validates an optional social or website URL. Returns null when the field is
 * empty or a valid https URL, otherwise a plain-language error naming the field.
 */
export function validateOptionalHttpsUrl(label: string, raw: string): string | null {
	const trimmed = raw.trim();
	if (!trimmed) return null;
	let parsed: URL;
	try {
		parsed = new URL(trimmed);
	} catch {
		return `${label} must be a valid URL.`;
	}
	if (parsed.protocol !== 'https:') {
		return `${label} must start with https://`;
	}
	return null;
}