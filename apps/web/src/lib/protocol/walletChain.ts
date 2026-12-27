// apps/web/src/lib/protocol/walletChain.ts

/**
 * Normalizes a chain id reported by an EIP-1193 wallet to a positive integer.
 * Accepts 0x-prefixed hex strings (the EIP-1193 standard), decimal strings,
 * numbers, and bigints. Returns null when the value is missing or invalid.
 */
export function parseWalletChainId(value: unknown): number | null {
let parsed = Number.NaN;
if (typeof value === "number") {
	parsed = value;
} else if (typeof value === "bigint") {
	parsed = Number(value);
} else if (typeof value === "string") {
	const trimmed = value.trim();
	if (/^0x[0-9a-f]+$/i.test(trimmed)) {
		parsed = Number.parseInt(trimmed.slice(2), 16);
	} else if (/^[0-9]+$/.test(trimmed)) {
		parsed = Number.parseInt(trimmed, 10);
	}
}
return Number.isSafeInteger(parsed) && parsed > 0 ? parsed : null;
}

/**
 * True only when a wallet is connected, its chain id is known, and that chain
 * differs from the chain the user is viewing. Both sides are compared as numbers.
 */
export function walletNeedsChainSwitch(
isConnected: boolean,
walletChainId: number | null,
viewedChainId: number | string
): boolean {
if (!isConnected) return false;
const walletId = parseWalletChainId(walletChainId);
const viewedId = parseWalletChainId(viewedChainId);
if (walletId === null || viewedId === null) return false;
return walletId !== viewedId;
}
