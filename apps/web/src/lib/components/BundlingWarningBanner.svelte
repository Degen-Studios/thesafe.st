<!-- apps/web/src/lib/components/BundlingWarningBanner.svelte -->
<script lang="ts">
	import { explorerAddressUrl, shortenAddress } from '#lib/protocol/chains.ts';
	import { formatBundlingSpan, type BundlingResult } from '#lib/protocol/bundlingCheck.ts';

	// Informational heads-up only: never gates, delays, or blocks any trade.
	let { chainId, result }: { chainId: number; result: BundlingResult } = $props();

	const message = $derived(
		`${result.walletCount} separate wallets each bought near the per-buy cap (${(
			result.combinedSupplyBps / 100
		).toFixed(2)}% of total supply combined) within ${formatBundlingSpan(
			result.spanSeconds
		)}. One person or group can split buys across several wallets to stay under single-wallet limits, then sell together once lockups end. This warning is informational only, and buying and selling stay open.`
	);
</script>

{#if result.flagged}
	<section
		class="rounded-xl border border-warning/45 bg-warning/10 p-4"
		role="alert"
		data-testid="bundling-warning-banner"
	>
		<div class="flex flex-wrap items-center gap-2">
			<span class="badge badge-warning badge-sm font-mono text-[10px] font-bold">
				BUNDLING WARNING
			</span>
			<span
				class="badge badge-outline badge-sm border-warning/40 font-mono text-[10px] text-warning"
			>
				INFORMATIONAL ONLY
			</span>
		</div>

		<h2 class="mt-2 text-sm font-semibold text-base-content">
			Possible Coordinated Buying Detected
		</h2>
		<p class="mt-1 text-xs leading-relaxed text-base-content/80">{message}</p>

		<details class="mt-2 text-xs">
			<summary class="cursor-pointer font-medium text-warning hover:underline">
				View the {result.walletCount} flagged wallets
			</summary>
			<ul class="mt-2 space-y-1.5">
				{#each result.wallets as wallet (wallet.address)}
					<li class="flex flex-wrap items-center gap-x-2 gap-y-0.5 font-mono text-[11px]">
						{#if explorerAddressUrl(chainId, wallet.address)}
							<a
								href={explorerAddressUrl(chainId, wallet.address)}
								target="_blank"
								rel="noreferrer"
								class="text-primary hover:underline"
							>
								{shortenAddress(wallet.address)}
							</a>
						{:else}
							<span>{shortenAddress(wallet.address)}</span>
						{/if}
						<span class="text-base-content/70">{(wallet.supplyBps / 100).toFixed(2)}% of supply</span>
						<span class="text-base-content/55">
							{wallet.buyCount} {wallet.buyCount === 1 ? 'buy' : 'buys'}
						</span>
					</li>
				{/each}
			</ul>
		</details>
	</section>
{/if}