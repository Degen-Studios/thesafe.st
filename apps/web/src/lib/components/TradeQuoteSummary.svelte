<!-- apps/web/src/lib/components/TradeQuoteSummary.svelte -->
<script lang="ts">
	import { formatEth, formatToken } from '#lib/protocol/chains.ts';

	interface TradeQuote {
		outputWei: bigint;
		priceImpactBps: number;
		exceedsImpactCap: boolean;
	}

	let {
		side,
		symbol,
		quote,
		slippageBps = $bindable(100)
	}: {
		side: 'buy' | 'sell';
		symbol: string;
		quote: TradeQuote | null;
		slippageBps: number;
	} = $props();
</script>

<div class="flex items-center justify-between text-xs">
	<span
		class="text-base-content/70"
		title="Cancels your trade automatically if the price moves against you by more than this percent before confirmation."
	>
		Max price swing (slippage)
	</span>
	<div class="flex gap-1">
		{#each [50, 100, 200] as bps}
			<button
				type="button"
				class="btn btn-xs font-mono {slippageBps === bps ? 'btn-neutral' : 'btn-ghost'}"
				onclick={() => (slippageBps = bps)}
			>
				{(bps / 100).toFixed(1)}%
			</button>
		{/each}
	</div>
</div>

{#if quote}
	<div class="rounded-lg border border-base-300 bg-base-100 p-3 font-mono text-xs">
		<div class="flex justify-between">
			<span class="text-base-content/65">You get (est.)</span>
			<span class="text-base-content">
				{side === 'buy'
					? `${formatToken(quote.outputWei)} ${symbol}`
					: `${formatEth(quote.outputWei, 6)} ETH`}
			</span>
		</div>
		<div class="mt-1 flex justify-between">
			<span class="text-base-content/65">Token price impact</span>
			<span class={quote.exceedsImpactCap ? 'text-error' : 'text-primary'}>
				{(quote.priceImpactBps / 100).toFixed(2)}% / 3.00% max
			</span>
		</div>
		<p class="mt-1 text-[11px] leading-snug text-base-content/60" data-testid="price-impact-note">
			How much this trade moves the token's price, not a fee. Trades that would move it 3% or more are rejected.
		</p>
	</div>
{/if}
