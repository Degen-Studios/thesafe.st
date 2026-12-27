<!-- apps/web/src/lib/components/SuiteAddresses.svelte -->
<script lang="ts">
	import { explorerAddressUrl, shortenAddress } from '#lib/protocol/chains.ts';
	import type { LaunchRow } from '#lib/api.ts';

	let { chainId, launch }: { chainId: number; launch: LaunchRow } = $props();

	let copiedAddr = $state<string | null>(null);

	async function copyAddress(addr: string) {
		try {
			await navigator.clipboard.writeText(addr);
			copiedAddr = addr;
			setTimeout(() => {
				if (copiedAddr === addr) copiedAddr = null;
			}, 1500);
		} catch {
			// Clipboard API unavailable.
		}
	}

	let launchId = $derived(launch.launch_id);
	let suiteContracts = $derived([
		{ label: 'SafeSuperToken', address: launch.token, url: explorerAddressUrl(chainId, launch.token) },
		{ label: 'BondingCurve', address: launch.curve, url: explorerAddressUrl(chainId, launch.curve) },
		{ label: 'LP Adapter', address: launch.lp_adapter, url: explorerAddressUrl(chainId, launch.lp_adapter) },
		{ label: 'FeeDisbursement (FDC)', address: launch.fdc, url: explorerAddressUrl(chainId, launch.fdc) },
		{ label: 'AutonomousTreasury (T1)', address: launch.treasury, url: explorerAddressUrl(chainId, launch.treasury) },
		{ label: 'BoostVault', address: launch.boost_vault, url: explorerAddressUrl(chainId, launch.boost_vault) },
		{ label: 'CTOGovernor', address: launch.governor, url: explorerAddressUrl(chainId, launch.governor) }
	]);
</script>

<!-- Immutable 7-Contract Suite Addresses -->
<section class="rounded-xl border border-base-300 bg-base-200 p-5">
	<h2 class="text-base font-semibold text-base-content">Immutable 7-Contract Suite</h2>
	<p class="mt-0.5 text-xs text-base-content/65">
		Launch ID: <span class="font-mono text-primary break-all">{launchId}</span>
	</p>
	<div class="mt-4 divide-y divide-base-300/70 font-mono text-xs">
		{#each suiteContracts as item (item.label)}
			<div class="flex flex-wrap items-center justify-between gap-2 py-2.5">
				<span class="text-base-content/75">{item.label}</span>
				<div class="flex items-center gap-2">
					{#if item.url}
						<a href={item.url} target="_blank" rel="noreferrer" class="text-primary hover:underline">
							{shortenAddress(item.address, 8, 6)}
						</a>
					{:else}
						<span>{shortenAddress(item.address, 8, 6)}</span>
					{/if}
					<button
						type="button"
						class="btn btn-ghost btn-xs font-mono text-[10px]"
						onclick={() => copyAddress(item.address)}
					>
						{copiedAddr === item.address ? 'Copied' : 'Copy'}
					</button>
				</div>
			</div>
		{/each}
	</div>
</section>
