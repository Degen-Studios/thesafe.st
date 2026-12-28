<!-- apps/web/src/lib/components/Navbar.svelte -->
<script lang="ts">
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { onMount } from 'svelte';

	import { getChainById, SELECTABLE_CHAINS, shortenAddress } from '#lib/protocol/chains.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import {
		buildChainSwitchUrl,
		chainIdFromUrl,
		readLastChainId,
		writeLastChainId,
	} from '#lib/protocol/chainRouting.ts';
	import ChainIcon from '#lib/components/ChainIcon.svelte';
	import { walletNeedsChainSwitch } from '#lib/protocol/walletChain.ts';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';
	import { LAUNCH_PAUSE_BUTTON_TITLE, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let currentPath = $derived(page.url.pathname);
	// The chain the user is viewing: URL wins, otherwise the wallet's selected chain.
	let viewedChainId = $derived(
		chainIdFromUrl(page.url.pathname, page.url.search) ?? wallet.selectedChainId
	);
	let activeChain = $derived(getChainById(viewedChainId));
	let showWalletMenu = $state(false);
	// Show the wallet switch only when a connected wallet reports a known chain
	// that differs from the chain being viewed.
	let showWalletSwitch = $derived(
		walletNeedsChainSwitch(wallet.isConnected, wallet.chainId, viewedChainId)
	);
	let walletSwitchHint = $derived(
		`Your wallet is on ${chainName(wallet.chainId)}. Switch it to ${chainName(viewedChainId)} to trade here.`
	);

	onMount(() => {
		void wallet.reconnectSilently();
		const selectableIds = SELECTABLE_CHAINS.map((chain) => chain.id);
		const fromUrl = chainIdFromUrl(page.url.pathname, page.url.search);
		if (fromUrl !== null && selectableIds.includes(fromUrl)) {
			wallet.selectedChainId = fromUrl;
			writeLastChainId(fromUrl);
		} else {
			const restored = readLastChainId(selectableIds);
			if (restored !== null && restored !== wallet.selectedChainId) {
				wallet.selectedChainId = restored;
			}
		}
	});

	// Keep the selected chain in sync when the URL changes (back/forward, link clicks).
	$effect(() => {
		const urlChainId = chainIdFromUrl(page.url.pathname, page.url.search);
		const selectableIds = SELECTABLE_CHAINS.map((chain) => chain.id);
		if (urlChainId !== null && selectableIds.includes(urlChainId)) {
			if (wallet.selectedChainId !== urlChainId) {
				wallet.selectedChainId = urlChainId;
			}
			writeLastChainId(urlChainId);
		}
	});

	function handleChainSelect(event: Event) {
		const target = event.currentTarget as HTMLSelectElement;
		const id = Number.parseInt(target.value, 10);
		writeLastChainId(id);
		wallet.selectedChainId = id;
		const next = buildChainSwitchUrl(page.url.pathname, page.url.search, id);
		const current = `${page.url.pathname}${page.url.search}`;
		if (next !== current) {
			void goto(next);
		}
	}
</script>

<header class="sticky top-0 z-40 border-b border-base-300/80 bg-base-100/90 backdrop-blur-md">
	<div class="mx-auto flex max-w-7xl flex-wrap items-center justify-between gap-2 px-4 py-3">
		<div class="flex flex-wrap items-center gap-3 sm:gap-4">
			<a href="/" class="flex items-center gap-2 text-lg font-bold tracking-tight">
				<img src="/logo.svg" alt="TheSafe.st" width="32" height="32" class="h-8 w-8 rounded-lg" />
				<span>TheSafe<span class="text-primary">.st</span></span>
			</a>

			<nav class="flex flex-wrap items-center gap-0.5 text-sm font-medium">
				<a
					href="/"
					class="rounded-lg px-2.5 py-1.5 transition {currentPath === '/'
						? 'bg-base-300 text-primary'
						: 'text-base-content/75 hover:bg-base-200 hover:text-base-content'}"
				>
					Explore
				</a>
				{#if LAUNCHES_PAUSED}
					<!-- Launch entry disabled while new launches are paused. Trading is unaffected. -->
					<button
						type="button"
						class="cursor-not-allowed rounded-lg px-2.5 py-1.5 text-base-content/40"
						disabled
						title={LAUNCH_PAUSE_BUTTON_TITLE}
						data-testid="nav-launch-btn"
					>
						Launch
					</button>
				{:else}
					<a
						href="/launch"
						class="rounded-lg px-2.5 py-1.5 transition {currentPath.startsWith('/launch')
							? 'bg-base-300 text-primary'
							: 'text-base-content/75 hover:bg-base-200 hover:text-base-content'}"
					>
						Launch
					</a>
				{/if}
				<a
					href="/verify"
					class="rounded-lg px-2.5 py-1.5 transition {currentPath.startsWith('/verify')
						? 'bg-base-300 text-primary'
						: 'text-base-content/75 hover:bg-base-200 hover:text-base-content'}"
				>
					Verify
				</a>
				<a
					href="/audit"
					class="rounded-lg px-2.5 py-1.5 transition {currentPath.startsWith('/audit')
						? 'bg-base-300 text-primary'
						: 'text-base-content/75 hover:bg-base-200 hover:text-base-content'}"
				>
					Audit
				</a>
				{#if !PLATFORM_TOKEN_DELISTED}
					<a
						href="/migrate"
						class="rounded-lg px-2.5 py-1.5 transition {currentPath.startsWith('/migrate')
							? 'bg-base-300 text-primary'
							: 'text-base-content/75 hover:bg-base-200 hover:text-base-content'}"
					>
						Migrate
					</a>
				{/if}
				<a
					href="/whitepaper"
					class="rounded-lg px-2.5 py-1.5 transition {currentPath.startsWith('/whitepaper')
						? 'bg-base-300 text-primary'
						: 'text-base-content/75 hover:bg-base-200 hover:text-base-content'}"
				>
					Whitepaper
				</a>
			</nav>
		</div>

		<div class="ml-auto flex flex-wrap items-center justify-end gap-2">
			<div class="flex items-center gap-1.5" data-testid="chain-switcher">
				<ChainIcon chainId={activeChain.id} class="h-4 w-4" />
				<select
					aria-label="Select EVM network"
					class="select select-sm w-[9.5rem] border-base-300 bg-base-200 font-mono text-xs"
					value={viewedChainId}
					onchange={handleChainSelect}
				>
					{#each SELECTABLE_CHAINS as chain}
						<option value={chain.id} title={chain.name}>
							{chain.name}
						</option>
					{/each}
				</select>
			</div>

			{#if wallet.isConnected}
				{#if showWalletSwitch}
					<span
						class="hidden font-mono text-xs text-base-content/70 md:inline"
						data-testid="wallet-chain-hint"
					>
						Wallet: {chainName(wallet.chainId)}
					</span>
					<button
						class="btn btn-warning btn-sm w-32 font-mono text-xs"
						onclick={() => wallet.switchChain(viewedChainId)}
						title={walletSwitchHint}
						aria-label="Switch wallet to {chainName(viewedChainId)}. {walletSwitchHint}"
						data-testid="wallet-switch"
					>
						Switch wallet
					</button>
				{/if}
				<div class="flex items-center gap-2 rounded-lg border border-primary/30 bg-base-200 px-2.5 py-1.5">
					<span
						class="h-2 w-2 rounded-full bg-primary"
						title={wallet.activeWalletName ?? 'Connected wallet'}
					></span>
					<span class="font-mono text-xs text-base-content">
						{shortenAddress(wallet.address)}
					</span>
					<button
						class="ml-1 text-xs text-base-content/60 hover:text-error"
						onclick={() => wallet.disconnect()}
						title="Disconnect wallet"
					>
						Disconnect
					</button>
				</div>
			{:else if wallet.discoveredWallets.length > 1}
				<div class="relative">
					<button
						class="btn btn-primary btn-sm font-semibold"
						disabled={wallet.connecting}
						onclick={() => (showWalletMenu = !showWalletMenu)}
					>
						{wallet.connecting ? 'Connecting...' : 'Connect Wallet'}
					</button>
					{#if showWalletMenu}
						<div
							class="absolute right-0 top-full z-50 mt-2 w-56 rounded-xl border border-base-300 bg-base-200 p-1.5 shadow-xl"
						>
							{#each wallet.discoveredWallets as detail}
								<button
									class="flex w-full items-center gap-2.5 rounded-lg px-3 py-2 text-left text-sm transition hover:bg-base-300"
									onclick={() => {
										showWalletMenu = false;
										wallet.connect(detail);
									}}
								>
									<img src={detail.info.icon} alt="" class="h-5 w-5 rounded" />
									<span class="font-medium">{detail.info.name}</span>
								</button>
							{/each}
						</div>
					{/if}
				</div>
			{:else}
				<button
					class="btn btn-primary btn-sm font-semibold"
					disabled={wallet.connecting}
					onclick={() => wallet.connect(wallet.discoveredWallets[0])}
				>
					{wallet.connecting ? 'Connecting...' : 'Connect Wallet'}
				</button>
			{/if}
		</div>
	</div>

	{#if wallet.error}
		<div
			class="flex items-center justify-center gap-3 border-t border-error/30 bg-error/10 px-4 py-1.5 text-center text-xs text-error"
		>
			<span>{wallet.error}</span>
			<button
				type="button"
				class="btn btn-ghost btn-xs h-5 min-h-0 px-1.5 font-mono text-error hover:bg-error/20"
				aria-label="Dismiss wallet notice"
				onclick={() => (wallet.error = null)}
			>
				&times;
			</button>
		</div>
	{/if}
</header>
