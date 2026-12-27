<!-- apps/web/src/lib/components/LiveTicker.svelte -->
<script lang="ts">
	import type { LaunchRow } from '#lib/api.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import { formatEth, shortenAddress } from '#lib/protocol/chains.ts';
	import type { TickerItem } from '#lib/protocol/liveTicker.ts';

	let {
		items,
		launches,
		connected
	}: { items: TickerItem[]; launches: LaunchRow[]; connected: boolean } = $props();

	const KIND_LABEL: Record<TickerItem['kind'], string> = {
		launch: 'New launch',
		buy: 'Buy',
		sell: 'Sell',
		graduated: 'Graduated'
	};

	function symbolFor(item: TickerItem): string {
		const row = launches.find(
			(l) => l.chain_id === item.chainId && l.token.toLowerCase() === item.token.toLowerCase()
		);
		return row ? '$' + row.symbol : shortenAddress(item.token);
	}
</script>

<section
	class="mt-2 flex items-center gap-3 overflow-hidden rounded-xl border border-base-300 bg-base-200 px-3 py-1.5"
	data-testid="live-ticker"
	aria-label="Live launch and trade activity"
>
	<span
		class="flex shrink-0 items-center gap-1.5 font-mono text-[11px] font-semibold {connected
			? 'text-primary'
			: 'text-base-content/60'}"
	>
		<span class="inline-block h-2 w-2 rounded-full {connected ? 'bg-primary' : 'bg-base-content/40'}"></span>
		{connected ? 'LIVE' : 'RECENT'}
	</span>

	{#if items.length === 0}
		<span class="text-xs text-base-content/60">No recent activity yet.</span>
	{:else}
		<div class="ticker-viewport min-w-0 flex-1 overflow-hidden">
			<div class="ticker-track flex w-max items-center gap-6">
				{#each [0, 1] as copy (copy)}
					<div class="flex items-center gap-6" aria-hidden={copy === 1 ? 'true' : undefined}>
						{#each items as item (copy + '-' + item.id)}
							<a
								href={'/token/' + item.chainId + '/' + item.token}
								class="flex shrink-0 items-center gap-1.5 whitespace-nowrap font-mono text-xs hover:underline"
								tabindex={copy === 1 ? -1 : undefined}
							>
								<span
									class="font-semibold {item.kind === 'sell'
										? 'text-error'
										: item.kind === 'buy'
											? 'text-primary'
											: 'text-accent'}"
								>
									{KIND_LABEL[item.kind]}
								</span>
								<span class="text-base-content">{symbolFor(item)}</span>
								{#if item.ethWei && (item.kind === 'buy' || item.kind === 'sell')}
									<span class="text-base-content/70">{formatEth(item.ethWei, 4)} ETH</span>
								{/if}
								<span class="text-base-content/50">on {chainName(item.chainId)}</span>
							</a>
						{/each}
					</div>
				{/each}
			</div>
		</div>
	{/if}
</section>

<style>
	.ticker-track {
		animation: ticker-scroll 45s linear infinite;
	}
	/* Left padding keeps the first item clear of the LIVE/RECENT label, and the
	   fade mask softens items as they scroll out instead of clipping them hard. */
	.ticker-viewport {
		padding-left: 0.75rem;
		mask-image: linear-gradient(to right, transparent 0.5rem, black 2.25rem, black calc(100% - 1.5rem), transparent 100%);
		-webkit-mask-image: linear-gradient(to right, transparent 0.5rem, black 2.25rem, black calc(100% - 1.5rem), transparent 100%);
	}
	.ticker-viewport:hover .ticker-track,
	.ticker-viewport:focus-within .ticker-track {
		animation-play-state: paused;
	}
	@keyframes ticker-scroll {
		from {
			transform: translateX(0);
		}
		to {
			transform: translateX(-50%);
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.ticker-track {
			animation: none;
		}
		.ticker-viewport {
			overflow-x: auto;
		}
		.ticker-track > [aria-hidden='true'] {
			display: none;
		}
	}
</style>
