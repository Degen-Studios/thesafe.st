// apps/web/src/lib/protocol/chainRouting.ts
export const LAST_CHAIN_STORAGE_KEY = 'safest:lastChainId';

const TOKEN_ROUTE_RE = /^(\/token\/)(\d+)(?=\/|$)/;

/**
 * Rewrites a pathname+search pair so it points at the target chain:
 * - /token/<chainId>/... routes swap only the chainId segment;
 * - URLs with a ?chain= param swap only that param;
 * - otherwise the same path gains ?chain=<id>.
 * All other path segments and query params are preserved.
 */
export function buildChainSwitchUrl(
	pathname: string,
	search: string,
	targetChainId: number
): string {
	const tokenMatch = TOKEN_ROUTE_RE.exec(pathname);
	if (tokenMatch) {
		const basePath = pathname.slice(0, tokenMatch[1].length);
		const rest = pathname.slice(tokenMatch[1].length + tokenMatch[2].length);
		return `${basePath}${targetChainId}${rest}${search}`;
	}

	const params = new URLSearchParams(search.startsWith('?') ? search.slice(1) : search);
	if (params.has('chain')) {
		params.set('chain', String(targetChainId));
		const qs = params.toString();
		return `${pathname}${qs ? `?${qs}` : ''}`;
	}

	params.set('chain', String(targetChainId));
	const qs = params.toString();
	return `${pathname}${qs ? `?${qs}` : ''}`;
}

/**
 * Extracts the chain id implied by a URL: /token/<chainId>/... wins over ?chain=.
 * Returns null when neither is present or both are unparseable.
 */
export function chainIdFromUrl(pathname: string, search: string): number | null {
	const tokenMatch = TOKEN_ROUTE_RE.exec(pathname);
	if (tokenMatch) {
		return Number.parseInt(tokenMatch[2], 10);
	}
	const params = new URLSearchParams(search.startsWith('?') ? search.slice(1) : search);
	const raw = params.get('chain');
	if (raw && /^\d+$/.test(raw.trim())) {
		return Number.parseInt(raw.trim(), 10);
	}
	return null;
}

/**
 * Reads the last selected chain id from localStorage, returning null when
 * unavailable or unsupported. Guarded for SSR and private-mode failures.
 */
export function readLastChainId(supportedIds: readonly number[]): number | null {
	try {
		if (typeof window === 'undefined') return null;
		const raw = window.localStorage.getItem(LAST_CHAIN_STORAGE_KEY);
		if (!raw) return null;
		const id = Number.parseInt(raw, 10);
		if (!Number.isInteger(id)) return null;
		return supportedIds.includes(id) ? id : null;
	} catch {
		return null;
	}
}

/**
 * Persists the last selected chain id for next-visit chain restore.
 * Silently ignores storage failures.
 */
export function writeLastChainId(id: number): void {
	try {
		if (typeof window === 'undefined') return;
		window.localStorage.setItem(LAST_CHAIN_STORAGE_KEY, String(id));
	} catch {
		// Storage unavailable; non-fatal.
	}
}