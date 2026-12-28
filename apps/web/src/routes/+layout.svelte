<!-- apps/web/src/routes/+layout.svelte -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	import '../app.css';
	import Navbar from '#lib/components/Navbar.svelte';
	import { DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import { explorerAddressUrl, getChainById, shortenAddress } from '#lib/protocol/chains.ts';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';
	import { LAUNCH_PAUSE_BANNER, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let { children }: { children: Snippet } = $props();

	let activeChainId = $derived(wallet.selectedChainId);
	let activeChain = $derived(getChainById(activeChainId));
	let activeManifest = $derived(DEPLOYED_MANIFESTS[activeChainId] ?? null);

	let factoryUrl = $derived(
		activeManifest
			? explorerAddressUrl(activeChainId, activeManifest.contracts.tokenFactory)
			: null
	);
	let registryUrl = $derived(
		activeManifest
			? explorerAddressUrl(activeChainId, activeManifest.contracts.siblingRegistry)
			: null
	);
	let hookUrl = $derived(
		activeManifest
			? explorerAddressUrl(activeChainId, activeManifest.contracts.safeSuperHook)
			: null
	);
</script>

<svelte:head>
	<title>TheSafe.st | Verifiable Rug-Resistant Token Launchpad</title>
</svelte:head>

<div class="flex min-h-screen flex-col bg-base-100 text-base-content">
	<Navbar />

	<!-- Non-blocking unaudited beta notice. Informational only; never gates or disables buys. -->
	<div
		class="flex justify-center border-b border-warning/30 bg-warning/10 px-4 py-1.5 text-center text-xs leading-5 text-base-content/85"
		role="note"
		data-testid="unaudited-beta-banner"
	>
		<span class="inline-block max-w-3xl text-center">
			<span class="font-semibold text-warning">Unaudited beta:</span>
			no external audit yet. Tokens are rug-resistant by verifiable on-chain design, not risk-free.
			<a href="/audit" class="font-semibold text-primary hover:underline">Security details</a>
		</span>
	</div>

	<!-- Site-wide launch pause notice. Informational only; trading is never paused. -->
	{#if LAUNCHES_PAUSED}
		<div
			class="flex justify-center border-b border-info/35 bg-info/10 px-4 py-1.5 text-center text-xs leading-5 text-base-content/90"
			role="status"
			data-testid="launch-pause-banner"
		>
			<span class="inline-block max-w-3xl text-center font-medium">
				{LAUNCH_PAUSE_BANNER}
			</span>
		</div>
	{/if}

	<main class="mx-auto w-full max-w-7xl flex-1 px-4 py-6 sm:py-8">
		{@render children()}
	</main>

	<footer class="border-t border-base-300/80 bg-base-200/50" data-testid="protocol-footer">
		<div
			class="mx-auto flex max-w-7xl flex-col gap-4 px-4 py-6 text-xs text-base-content/70 md:flex-row md:items-center md:justify-between"
		>
			<div class="space-y-1">
				<div class="font-semibold text-base-content">
					TheSafe.st v1 Open Beta (SafeSuperToken Protocol)
				</div>
				<p class="max-w-2xl leading-relaxed">
					Tokens launched via TheSafe.st are rug-resistant by verifiable on-chain design and are
					never risk-free. Self-audited with automated security tools and stress tests; an
					independent external audit is pending (<a href="/audit" class="text-primary hover:underline">security review portal</a>).
				</p>
			</div>

			<div class="flex flex-wrap items-center gap-3 font-mono text-[11px]">
				<a href="/verify" class="link-hover font-semibold text-primary">Verify</a>
				<span class="text-base-content/30">|</span>
				<a href="/audit" class="link-hover font-semibold text-primary">Audit</a>
				<span class="text-base-content/30">|</span>
				{#if !PLATFORM_TOKEN_DELISTED}
					<a href="/genesis" class="link-hover font-semibold text-primary">Genesis Charter</a>
					<span class="text-base-content/30">|</span>
				{/if}
				<a href="/whitepaper" class="link-hover font-semibold text-primary">Whitepaper</a>
				<span class="text-base-content/30">|</span>
				<a
					href="https://x.com/TheSafe_st"
					target="_blank"
					rel="me noopener noreferrer"
					aria-label="TheSafe.st on X"
					class="link-hover font-semibold text-primary">X (@TheSafe_st)</a>
				<span class="text-base-content/30">|</span>
				{#if activeManifest}
					<span class="badge badge-primary badge-outline badge-xs">{activeChain.name}</span>
					{#if factoryUrl}
						<a href={`${factoryUrl}#code`} target="_blank" rel="noreferrer" class="link-hover text-primary">
							Factory {shortenAddress(activeManifest.contracts.tokenFactory)}
						</a>
					{:else}
						<span>Factory {shortenAddress(activeManifest.contracts.tokenFactory)}</span>
					{/if}
					<span class="text-base-content/30">|</span>
					{#if registryUrl}
						<a href={`${registryUrl}#code`} target="_blank" rel="noreferrer" class="link-hover text-primary">
							Registry {shortenAddress(activeManifest.contracts.siblingRegistry)}
						</a>
					{:else}
						<span>Registry {shortenAddress(activeManifest.contracts.siblingRegistry)}</span>
					{/if}
					<span class="text-base-content/30">|</span>
					{#if hookUrl}
						<a href={`${hookUrl}#code`} target="_blank" rel="noreferrer" class="link-hover text-primary">
							Hook {shortenAddress(activeManifest.contracts.safeSuperHook)}
						</a>
					{:else}
						<span>Hook {shortenAddress(activeManifest.contracts.safeSuperHook)}</span>
					{/if}
				{:else}
					<span class="badge badge-warning badge-outline badge-xs font-mono">
						{activeChain.name}: Pre-Launch (v1 Open Beta Pending)
					</span>
				{/if}
			</div>
		</div>
	</footer>
</div>
