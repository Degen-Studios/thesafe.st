// apps/web/src/lib/protocol/chainIcons.ts
function svgDataUri(svg: string): string {
	return `data:image/svg+xml,${encodeURIComponent(svg)}`;
}

const BASE_ICON = svgDataUri(
	'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">' +
		'<circle cx="12" cy="12" r="12" fill="#0052FF"/>' +
		'<rect x="6" y="6" width="12" height="12" rx="3" fill="#FFFFFF"/>' +
		'</svg>'
);

const ROBINHOOD_ICON = svgDataUri(
	'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">' +
		'<circle cx="12" cy="12" r="12" fill="#00C805"/>' +
		'</svg>'
);

const NEUTRAL_ICON = svgDataUri(
	'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">' +
		'<circle cx="12" cy="12" r="12" fill="#9CA3AF"/>' +
		'</svg>'
);

/**
 * Tiny inline SVG icon for a chain, as a data URI so it needs no network fetch.
 * Base gets its blue brand circle, Robinhood Chain its green circle, and
 * everything else a neutral gray placeholder.
 */
export function chainIconDataUri(chainId: number): string {
	if (chainId === 8453) return BASE_ICON;
	if (chainId === 4663) return ROBINHOOD_ICON;
	return NEUTRAL_ICON;
}