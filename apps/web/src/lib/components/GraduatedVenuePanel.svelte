<!-- apps/web/src/lib/components/GraduatedVenuePanel.svelte -->
<script lang="ts">
	import type { LaunchRow, SafetyVerification } from '#lib/api.ts';
	import { shortenAddress } from '#lib/protocol/chains.ts';

	let {
		launch,
		safety = null,
		swapUrl,
		swapCtaLabel,
		sealedPoolUrl
	}: {
		launch: LaunchRow;
		safety?: SafetyVerification | null;
		swapUrl: string | null;
		swapCtaLabel: string;
		sealedPoolUrl: string | null;
	} = $props();
</script>

<div
	class="mt-4 space-y-3 rounded-lg border border-primary/35 bg-primary/10 p-4 text-xs text-base-content/90"
	data-testid="graduated-dex-panel"
>
	<div class="flex flex-wrap items-center justify-between gap-2">
		<span class="font-semibold text-primary">
			Graduated to Permanently Sealed {launch.venue === 0 ? 'Uniswap V4 Pool' : 'Uniswap V2 Pair'}
		</span>
		<span class="badge badge-primary badge-xs font-mono">
			{safety?.lpSealed ? 'LP SEALED' : 'MIGRATED'}
		</span>
	</div>

	<div class="space-y-1 rounded-md border border-base-300 bg-base-100/80 p-2.5 font-mono text-[11px]">
		<div class="flex justify-between gap-2">
			<span class="text-base-content/60">Venue</span>
			<span>{launch.venue === 0 ? 'Uniswap V4 (SafeSuperHook 0x30CC)' : 'Uniswap V2 (LP Burned)'}</span>
		</div>
		{#if launch.venue === 0 && safety?.sealedPositionId}
			<div class="flex justify-between gap-2">
				<span class="text-base-content/60">Sealed Position NFT</span>
				<span class="text-primary">#{safety.sealedPositionId}</span>
			</div>
		{:else if launch.venue === 1 && launch.v2_pair}
			<div class="flex justify-between gap-2">
				<span class="text-base-content/60">V2 Pair</span>
				<span class="text-primary">{shortenAddress(launch.v2_pair)}</span>
			</div>
		{/if}
		<div class="flex justify-between gap-2">
			<span class="text-base-content/60">Spot Price Impact Cap</span>
			<span>3.00% max per swap</span>
		</div>
	</div>

	<div class="flex flex-wrap gap-2">
		{#if swapUrl}
			<a
				href={swapUrl}
				target="_blank"
				rel="noreferrer"
				class="btn btn-primary btn-sm flex-1 font-semibold"
				data-testid="uniswap-swap-cta"
			>
				{swapCtaLabel} &rarr;
			</a>
		{/if}
		{#if sealedPoolUrl}
			<a
				href={sealedPoolUrl}
				target="_blank"
				rel="noreferrer"
				class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
				data-testid="sealed-pool-link"
			>
				View Sealed {launch.venue === 0 ? 'Position' : 'Pair'}
			</a>
		{/if}
	</div>
</div>
