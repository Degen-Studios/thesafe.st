<!-- apps/web/src/lib/components/LaunchPreviewPanel.svelte -->
<script lang="ts">
	import type { Address, Hex } from 'viem';

	import type { DeploymentManifest } from '#lib/protocol/abis.ts';
	import { explorerAddressUrl, shortenAddress } from '#lib/protocol/chains.ts';

	// One predicted contract from TokenFactory.predictSuite().
	interface PredictedSuite {
		launchId: Hex;
		token: Address;
		curve: Address;
		lpAdapter: Address;
		feeDisbursement: Address;
		treasury: Address;
		boostVault: Address;
		governor: Address;
	}

	// Collapsible advanced preview of the deterministic CREATE2 suite addresses
	// computed live by the parent page via TokenFactory.predictSuite().
	let {
		chainId,
		manifest,
		predicted,
		predicting = false,
		nextNonce
	}: {
		chainId: number;
		manifest: DeploymentManifest | null;
		predicted: PredictedSuite | null;
		predicting?: boolean;
		nextNonce: bigint;
	} = $props();

	let previewOpen = $state(false);
	let explorerName = $derived(chainId === 4663 ? 'Blockscout' : 'BaseScan');
</script>

<section class="rounded-xl border border-base-300 bg-base-200 p-5">
	<button
		type="button"
		class="flex w-full items-center justify-between text-left"
		aria-expanded={previewOpen}
		onclick={() => (previewOpen = !previewOpen)}
	>
		<span>
			<span class="block text-sm font-semibold text-base-content">
				Preview contract addresses (advanced)
			</span>
			<span class="mt-0.5 block text-[11px] text-base-content/60">
				See the exact smart contract addresses your token will get before you sign.
			</span>
		</span>
		{#if predicting}
			<span class="loading loading-spinner loading-xs text-primary"></span>
		{:else}
			<span class="badge badge-outline border-primary/40 shrink-0 font-mono text-[11px] text-primary">
				NONCE #{nextNonce.toString()}
			</span>
		{/if}
	</button>

	{#if previewOpen}
		{#if predicted}
			<div class="mt-4 space-y-2 font-mono text-xs">
				<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
					<div class="text-[10px] uppercase text-base-content/55">Launch ID</div>
					<div class="mt-0.5 break-all text-[11px] text-primary">{predicted.launchId}</div>
				</div>
				{#each [
					['Token Contract (SafeSuperToken)', predicted.token],
					['Launch Curve (BondingCurve)', predicted.curve],
					['Locked Liquidity Manager (LP Adapter)', predicted.lpAdapter],
					['Fee Splitter (FDC)', predicted.feeDisbursement],
					['Token Treasury (AutonomousTreasury)', predicted.treasury],
					['Holder Rewards Vault (BoostVault)', predicted.boostVault],
					['Community Takeover Voting (CTOGovernor)', predicted.governor]
				] as [label, addr] (label)}
					<div class="flex items-center justify-between rounded-lg border border-base-300/80 bg-base-100 px-3 py-2">
						<span class="text-base-content/65">{label}</span>
						<span class="text-base-content">{shortenAddress(addr, 8, 6)}</span>
					</div>
				{/each}
			</div>
		{:else}
			<div class="mt-4 rounded-lg border border-dashed border-base-300 bg-base-100/60 p-4 text-xs text-base-content/65">
				Enter a Token Name and Ticker Symbol to preview all 7 smart contract addresses before you
				sign.
			</div>
		{/if}
		{#if manifest}
			<div class="mt-4 border-t border-base-300 pt-3 font-mono text-[11px] text-base-content/60">
				Factory:
				<a
					href={`${explorerAddressUrl(chainId, manifest.contracts.tokenFactory)}#code`}
					target="_blank"
					rel="noreferrer"
					class="text-primary hover:underline"
				>
					{manifest.contracts.tokenFactory}
				</a>
			</div>
		{/if}
	{/if}
</section>