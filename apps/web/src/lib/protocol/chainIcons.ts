// apps/web/src/lib/protocol/chainIcons.ts
//
// All icons share a 48x48 viewBox with a full-bleed circle (cx 24, cy 24, r 24)
// so edges land on whole pixels at the 16px and 12px render sizes.

function svgDataUri(svg: string): string {
	return `data:image/svg+xml,${encodeURIComponent(svg)}`;
}

const BASE_SVG =
	'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">' +
	'<circle cx="24" cy="24" r="24" fill="#0052FF"/>' +
	'<rect x="12" y="12" width="24" height="24" rx="6" fill="#FFFFFF"/>' +
	'</svg>';

const ROBINHOOD_SVG =
	'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">' +
	'<circle cx="24" cy="24" r="24" fill="#00C805"/>' +
	'</svg>';

const NEUTRAL_SVG =
	'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">' +
	'<circle cx="24" cy="24" r="24" fill="#9CA3AF"/>' +
	'</svg>';

/**
 * Raw inline SVG markup for a chain icon. Base gets its blue brand circle with
 * a white rounded square, Robinhood Chain its green circle, and everything
 * else a neutral gray placeholder.
 */
export function chainIconSvg(chainId: number): string {
	if (chainId === 8453) return BASE_SVG;
	if (chainId === 4663) return ROBINHOOD_SVG;
	return NEUTRAL_SVG;
}

/**
 * Tiny inline SVG icon for a chain, as a data URI so it needs no network fetch.
 */
export function chainIconDataUri(chainId: number): string {
	return svgDataUri(chainIconSvg(chainId));
}
