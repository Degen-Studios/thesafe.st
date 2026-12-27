// apps/web/src/lib/protocol/liveTicker.ts
import type { LaunchRow, StreamEvent, TradeRow } from '../api.ts';

export interface TickerItem {
	id: string;
	kind: 'launch' | 'buy' | 'sell' | 'graduated';
	chainId: number;
	token: string;
	ethWei: string | null;
	blockNumber: number;
	timestamp: number | null;
}

/** Identity of a trade across live and history sources, for merge dedupe. */
function tradeKey(item: TickerItem): string {
	return `${item.chainId}|${item.token}|${item.kind}|${item.blockNumber}`;
}

/** Maps a live SSE event to a ticker item; returns null for events the ticker ignores. */
export function tickerItemFromStreamEvent(ev: StreamEvent): TickerItem | null {
	let kind: TickerItem['kind'];
	switch (ev.eventType) {
		case 'launch_registered':
			kind = 'launch';
			break;
		case 'trade':
			kind = ev.payload.side === 'sell' ? 'sell' : 'buy';
			break;
		case 'graduated':
			kind = 'graduated';
			break;
		default:
			return null;
	}
	return {
		id: [ev.txHash ?? '', ev.eventType, ev.token ?? ''].join('-'),
		kind,
		chainId: ev.chainId,
		token: ev.token ?? '',
		ethWei: typeof ev.payload.ethAmount === 'string' ? ev.payload.ethAmount : null,
		blockNumber: ev.blockNumber,
		timestamp: null
	};
}

/**
 * Builds ticker items from indexer data: one launch item per launch row
 * (timestamped at deployment) plus buy/sell items from the trade history.
 * tradesByToken is keyed by chain_id + '-' + token.toLowerCase(). Output is
 * sorted timestamp descending, then blockNumber descending.
 */
export function historyTickerItems(
	launches: readonly LaunchRow[],
	tradesByToken: ReadonlyMap<string, readonly TradeRow[]>
): TickerItem[] {
	const items: TickerItem[] = [];
	for (const row of launches) {
		items.push({
			id: `${row.chain_id}-launch_registered-${row.token}`,
			kind: 'launch',
			chainId: row.chain_id,
			token: row.token,
			ethWei: row.eth_raised,
			blockNumber: row.deployed_block,
			timestamp: row.deployed_timestamp
		});
	}
	for (const trades of tradesByToken.values()) {
		for (const trade of trades) {
			items.push({
				id: `${trade.tx_hash}-trade-${trade.token}`,
				kind: trade.side === 'sell' ? 'sell' : 'buy',
				chainId: trade.chain_id,
				token: trade.token,
				ethWei: trade.eth_amount,
				blockNumber: trade.block_number,
				timestamp: trade.block_timestamp
			});
		}
	}
	items.sort((a, b) => {
		const at = a.timestamp ?? 0;
		const bt = b.timestamp ?? 0;
		if (at !== bt) return bt - at;
		return b.blockNumber - a.blockNumber;
	});
	return items;
}

/**
 * Merges live and history items for the ticker. Live items keep their given
 * order and come first; history fills in only what is not already covered,
 * deduped by id and, for trades, by chain, token, kind, and block number.
 * Capped at limit. With no live items, the most recent history shows through.
 */
export function mergeTicker(
	live: readonly TickerItem[],
	history: readonly TickerItem[],
	limit = 12
): TickerItem[] {
	const out: TickerItem[] = [];
	const seenIds = new Set<string>();
	const seenTrades = new Set<string>();
	// Launches and graduations happen once per token, so dedupe them by chain, token, and kind.
	const seenOnce = new Set<string>();
	const onceKey = (item: TickerItem): string =>
		item.chainId + '|' + item.token.toLowerCase() + '|' + item.kind;
	const accept = (item: TickerItem): void => {
		if (seenIds.has(item.id)) return;
		const isTrade = item.kind === 'buy' || item.kind === 'sell';
		if (isTrade && seenTrades.has(tradeKey(item))) return;
		if (!isTrade && seenOnce.has(onceKey(item))) return;
		seenIds.add(item.id);
		if (isTrade) seenTrades.add(tradeKey(item));
		else seenOnce.add(onceKey(item));
		out.push(item);
	};
	for (const item of live) {
		if (out.length >= limit) break;
		accept(item);
	}
	for (const item of history) {
		if (out.length >= limit) break;
		accept(item);
	}
	return out;
}