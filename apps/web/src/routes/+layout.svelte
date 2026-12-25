<!-- apps/web/src/routes/+layout.svelte -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	import '../app.css';
	import Navbar from '#lib/components/Navbar.svelte';
	import { BASE_SEPOLIA_MANIFEST } from '#lib/protocol/abis.ts';
	import { explorerAddressUrl, shortenAddress } from '#lib/protocol/chains.ts';

	let { children }: { children: Snippet } = $props();

	const factoryUrl = `${explorerAddressUrl(84532, BASE_SEPOLIA_MANIFEST.contracts.tokenFactory)}#code`;
	const registryUrl = `${explorerAddressUrl(84532, BASE_SEPOLIA_MANIFEST.contracts.siblingRegistry)}#code`;
	const hookUrl = `${explorerAddressUrl(84532, BASE_SEPOLIA_MANIFEST.contracts.safeSuperHook)}#code`;
</script>

<svelte:head>
	<title>TheSafe.st | Verifiable Rug-Resistant Token Launchpad</title>
</svelte:head>

<div class="flex min-h-screen flex-col bg-base-100 text-base-content">
	<Navbar />

	<main class="mx-auto w-full max-w-7xl flex-1 px-4 py-6 sm:py-8">
		{@render children()}
	</main>

	<footer class="border-t border-base-300/80 bg-base-200/50">
		<div class="mx-auto flex max-w-7xl flex-col gap-4 px-4 py-6 text-xs text-base-content/70 md:flex-row md:items-center md:justify-between">
			<div class="space-y-1">
				<div class="font-semibold text-base-content">
					TheSafe.st v1 (SafeSuperToken Protocol)
				</div>
				<p class="max-w-2xl leading-relaxed">
					Tokens launched via TheSafe.st are rug-resistant by verifiable on-chain design and are
					never risk-free. Verify immutable contract bytecode and on-chain proofs before trading.
				</p>
			</div>

			<div class="flex flex-wrap items-center gap-3 font-mono text-[11px]">
				<a href={factoryUrl} target="_blank" rel="noreferrer" class="link-hover text-primary">
					Factory {shortenAddress(BASE_SEPOLIA_MANIFEST.contracts.tokenFactory)}
				</a>
				<span class="text-base-content/30">|</span>
				<a href={registryUrl} target="_blank" rel="noreferrer" class="link-hover text-primary">
					Registry {shortenAddress(BASE_SEPOLIA_MANIFEST.contracts.siblingRegistry)}
				</a>
				<span class="text-base-content/30">|</span>
				<a href={hookUrl} target="_blank" rel="noreferrer" class="link-hover text-primary">
					Hook {shortenAddress(BASE_SEPOLIA_MANIFEST.contracts.safeSuperHook)}
				</a>
			</div>
		</div>
	</footer>
</div>
