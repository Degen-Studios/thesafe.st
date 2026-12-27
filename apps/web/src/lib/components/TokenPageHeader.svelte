<!-- apps/web/src/lib/components/TokenPageHeader.svelte -->
<script lang="ts">
	import type { LaunchRow } from '#lib/api.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import { chainIconDataUri } from '#lib/protocol/chainIcons.ts';
	import { formatEth, presetLabel, shortenAddress, venueLabel } from '#lib/protocol/chains.ts';
	import { isPlatformToken } from '#lib/protocol/explorePin.ts';

	// Token identity header: name, symbol, chain, venue, curve, lockup, fees, and
	// the deployer and volume summary. $SAFEST also shows the vault brand logo.
	let { chainId, launch }: { chainId: number; launch: LaunchRow } = $props();
</script>

<section class="rounded-2xl border border-base-300 bg-base-200 p-5 sm:p-6">
	<div class="flex flex-wrap items-start justify-between gap-4">
		<div class="flex items-start gap-3">
			{#if isPlatformToken(launch.token)}
				<img
					src="/logo.svg"
					alt="$SAFEST"
					width="48"
					height="48"
					class="h-10 w-10 shrink-0 rounded-xl sm:h-12 sm:w-12"
				/>
			{/if}
			<div>
				<div class="flex flex-wrap items-center gap-2">
					<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-3xl">
						{launch.name}
					</h1>
					<span class="font-mono text-lg font-semibold text-primary">${launch.symbol}</span>
				</div>
				<div class="mt-2 flex flex-wrap items-center gap-2 font-mono text-xs">
					<span class="badge badge-ghost gap-1" title="Chain ID {chainId}">
						<img src={chainIconDataUri(chainId)} alt="" class="h-3 w-3 rounded-full" />
						Chain: {chainName(chainId)}
					</span>
					<span class="badge badge-ghost">{venueLabel(launch.venue)}</span>
					<span class="badge badge-ghost">{presetLabel(launch.preset)} Curve</span>
					<span class="badge badge-ghost">{Math.round(launch.lockup_period / 86_400)}d Lockup</span>
					<span class="badge badge-ghost">
						Creator Fee: {(launch.buy_creator_fee_bps / 100).toFixed(2)}% / {(launch.sell_creator_fee_bps / 100).toFixed(2)}%
					</span>
				</div>
			</div>
		</div>

		<div class="flex flex-col items-end gap-1 font-mono text-xs">
			<span class="text-base-content/60">
				Deployer: {shortenAddress(launch.deployer)}
			</span>
			<span class="text-base-content/60">
				Volume: {formatEth(launch.volume_eth, 4)} ETH ({launch.trade_count} trades)
			</span>
		</div>
	</div>
</section>
