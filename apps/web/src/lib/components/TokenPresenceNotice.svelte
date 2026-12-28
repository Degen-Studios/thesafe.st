<!-- apps/web/src/lib/components/TokenPresenceNotice.svelte -->
<script lang="ts">
	import { chainName } from '#lib/protocol/chainNames.ts';
	import type { PresenceState } from '#lib/protocol/tokenPresence.ts';

	let {
		presence,
		chainId,
		address,
		officialChains,
		onRetry
	}: {
		presence: PresenceState | 'checking';
		chainId: number;
		address: string;
		officialChains: number[];
		onRetry: () => void;
	} = $props();
</script>

{#if presence === 'not_deployed'}
	<div class="rounded-xl border border-base-300 bg-base-200 p-6 text-sm">
		<div class="font-semibold text-base-content">This token isn't on {chainName(chainId)}.</div>
		{#if officialChains.length > 0}
			<p class="mt-2 text-xs text-base-content/70">
				It is an official TheSafe.st launch on another supported chain:
			</p>
			<div class="mt-3 flex flex-wrap gap-2">
				{#each officialChains as otherChain (otherChain)}
					<a
						href={`/token/${otherChain}/${encodeURIComponent(address)}`}
						class="btn btn-primary btn-sm font-mono text-xs"
					>
						View on {chainName(otherChain)}
					</a>
				{/each}
			</div>
		{:else}
			<p class="mt-1 text-xs text-base-content/70">
				It is not an official TheSafe.st launch on any other supported chain.
			</p>
		{/if}
	</div>
{:else if presence === 'unofficial'}
	<div class="rounded-xl border border-error/40 bg-error/10 p-6 text-sm text-error">
		<div class="font-semibold">Not an official TheSafe.st token</div>
		<p class="mt-1 text-xs">
			This address exists on {chainName(chainId)}, but it is not registered as an official
			TheSafe.st token. Do not buy it expecting TheSafe.st protections.
		</p>
	</div>
{:else if presence === 'unverified'}
	<div class="rounded-xl border border-base-300 bg-base-200 p-6 text-sm">
		<div class="font-semibold text-base-content">Could not verify right now. Try again.</div>
		<button
			type="button"
			class="btn btn-primary btn-sm mt-3 font-mono text-xs"
			onclick={onRetry}
		>
			Retry
		</button>
	</div>
{/if}
