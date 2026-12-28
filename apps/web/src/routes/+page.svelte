<!-- apps/web/src/routes/+page.svelte -->
<script lang="ts">
	import { goto } from '$app/navigation';
	import { onMount } from 'svelte';
	import { isAddress } from 'viem';

	import {
		getChains,
		getHealth,
		getLaunchDetail,
		getLaunches,
		getLaunchTrades,
		subscribeEvents,
		tokenLogoUrl,
		type ChainSummary,
		type HealthResponse,
		type LaunchRow,
		type StreamEvent
	} from '#lib/api.ts';
	import LiveTicker from '#lib/components/LiveTicker.svelte';
	import PlatformTokenHero from '#lib/components/PlatformTokenHero.svelte';
	import TldrPanel from '#lib/components/TldrPanel.svelte';
	import { BASE_MAINNET_MANIFEST, DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import {
		DEFAULT_CHAIN_ID,
		explorerAddressUrl,
		formatEth,
		getChainById,
		parseBigIntSafe,
		presetLabel,
		resolveInitialExplorerChainFilter,
		PLATFORM_TOKEN_ADDRESS,
		SELECTABLE_CHAINS,
		shortenAddress,
		venueLabel
	} from '#lib/protocol/chains.ts';
	import { curveMarketCapWei, sortLaunches, type ExploreSort } from '#lib/protocol/exploreSort.ts';
	import {
		historyTickerItems,
		mergeTicker,
		tickerItemFromStreamEvent,
		type TickerItem
	} from '#lib/protocol/liveTicker.ts';
	import {
		isPlatformToken,
		missingPinnedChainIds,
		pinnedChainIds,
		knownPlatformLaunch,
		pinPlatformToken,
		PLATFORM_TOKEN_DELISTED,
		PLATFORM_TOKEN_LABEL
	} from '#lib/protocol/explorePin.ts';
	import { LAUNCH_PAUSE_BUTTON_TITLE, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let health = $state<HealthResponse | null>(null);
	let chains = $state<ChainSummary[]>([]);
	let launches = $state<LaunchRow[]>([]);
	let recentEvents = $state<StreamEvent[]>([]);
	let sseConnected = $state(false);
	let loading = $state(true);
	let apiError = $state<string | null>(null);

	let filterChainId = $state<string>(resolveInitialExplorerChainFilter(DEFAULT_CHAIN_ID));
	let filterVenue = $state<string>('all');
	let filterGraduated = $state<string>('all');
	let sortBy = $state<ExploreSort>('recent');
	// The API sorts by recent or volume only; market cap is sorted client-side.
	let apiSort = $derived<'recent' | 'volume'>(sortBy === 'volume' ? 'volume' : 'recent');
	let liveTicker = $state<TickerItem[]>([]);
	let historyTicker = $state<TickerItem[]>([]);
	let tickerItems = $derived(
		mergeTicker(liveTicker, historyTicker, 12).filter(
			(item) => !(PLATFORM_TOKEN_DELISTED && isPlatformToken(item.token))
		)
	);
	let fetchedPlatformRows = $state<LaunchRow[]>([]);
	let heroLaunches = $derived([...launches, ...fetchedPlatformRows]);

	let verifyInput = $state('');
	let verifyError = $state<string | null>(null);

	let activeManifest = $derived(
		DEPLOYED_MANIFESTS[wallet.selectedChainId] ??
			DEPLOYED_MANIFESTS[DEFAULT_CHAIN_ID] ??
			BASE_MAINNET_MANIFEST
	);
	let activeChain = $derived(getChainById(activeManifest.chainId));
	let activeChainSummary = $derived(
		chains.find((c) => c.chainId === activeManifest.chainId) ?? null
	);
	let activeExplorerLabel = $derived(activeManifest.chainId === 4663 ? 'Blockscout' : 'BaseScan');
	let factoryExplorerUrl = $derived(
		explorerAddressUrl(activeManifest.chainId, activeManifest.contracts.tokenFactory)
	);
	let registryExplorerUrl = $derived(
		explorerAddressUrl(activeManifest.chainId, activeManifest.contracts.siblingRegistry)
	);
	let hookExplorerUrl = $derived(
		explorerAddressUrl(activeManifest.chainId, activeManifest.contracts.safeSuperHook)
	);

	const selectableChainIdList = SELECTABLE_CHAINS.map((c) => c.id);
	const selectableChainIds = new Set(selectableChainIdList);
	let visibleLaunches = $derived(
		(filterChainId === 'all'
			? launches.filter((l) => selectableChainIds.has(l.chain_id))
			: launches
		).filter((l) => !(PLATFORM_TOKEN_DELISTED && isPlatformToken(l.token)))
	);
	let displayLaunches = $derived(
		pinPlatformToken(
			sortLaunches(visibleLaunches, sortBy),
			fetchedPlatformRows,
			{ chainId: filterChainId, venue: filterVenue, graduated: filterGraduated },
			selectableChainIdList
		)
	);

	// Fetches the $SAFEST row for any pinned chain the list response left out.
	async function ensurePlatformRows(rows: LaunchRow[]) {
		const ids = pinnedChainIds(filterChainId, selectableChainIdList);
		const missing = missingPinnedChainIds([...rows, ...fetchedPlatformRows], ids);
		if (missing.length === 0) return;
		const results = await Promise.all(
			missing.map((id) =>
				getLaunchDetail(id, PLATFORM_TOKEN_ADDRESS)
					.then((d) => d.launch)
					.catch(() => null)
			)
		);
		const found = missing
			.map((id, i) => {
				const row = results[i];
				if (row && isPlatformToken(row.token)) return row;
				return knownPlatformLaunch(id);
			})
			.filter((r): r is LaunchRow => r !== null);
		if (found.length === 0) return;
		const foundChains = new Set(found.map((r) => r.chain_id));
		fetchedPlatformRows = [
			...fetchedPlatformRows.filter((r) => !foundChains.has(r.chain_id)),
			...found
		];
	}

	async function loadProtocolData() {
		loading = true;
		apiError = null;
		try {
			const [healthRes, chainsRes, launchesRes] = await Promise.all([
				getHealth(),
				getChains(),
				getLaunches({
					chainId: filterChainId === 'all' ? undefined : Number(filterChainId),
					venue: filterVenue === 'all' ? undefined : Number(filterVenue),
					graduated:
						filterGraduated === 'all' ? undefined : filterGraduated === 'graduated',
					sort: apiSort,
					limit: 50
				})
			]);
			health = healthRes;
			chains = chainsRes;
			launches = launchesRes;
			await ensurePlatformRows(launchesRes);
			void loadTickerHistory(launchesRes);
		} catch (err) {
			await ensurePlatformRows(launches);
			apiError =
				err instanceof Error
					? err.message
					: 'Indexer API unreachable. On-chain verification still works via direct token lookup.';
		} finally {
			loading = false;
		}
	}

	async function loadFilteredLaunches() {
		try {
			const rows = await getLaunches({
				chainId: filterChainId === 'all' ? undefined : Number(filterChainId),
				venue: filterVenue === 'all' ? undefined : Number(filterVenue),
				graduated: filterGraduated === 'all' ? undefined : filterGraduated === 'graduated',
				sort: apiSort,
				limit: 50
			});
			launches = rows;
			await ensurePlatformRows(rows);
		} catch {
			// Retain existing launches if filter refresh fails transiently.
			await ensurePlatformRows(launches);
		}
	}

	// Idle fallback for the ticker: recent launches plus their recent trades.
	async function loadTickerHistory(rows: LaunchRow[]) {
		const sample = rows
			.filter((row) => !(PLATFORM_TOKEN_DELISTED && isPlatformToken(row.token)))
			.slice(0, 8);
		const results = await Promise.allSettled(
			sample.map((row) => getLaunchTrades(row.chain_id, row.token))
		);
		const trades = new Map<string, Awaited<ReturnType<typeof getLaunchTrades>>>();
		results.forEach((res, i) => {
			if (res.status !== 'fulfilled') return;
			const row = sample[i];
			trades.set(row.chain_id + '-' + row.token.toLowerCase(), res.value);
		});
		historyTicker = historyTickerItems(rows, trades);
	}

	onMount(() => {
		void loadProtocolData();
		const unsubscribe = subscribeEvents(
			(ev) => {
				recentEvents = [ev, ...recentEvents].slice(0, 12);
				const item = tickerItemFromStreamEvent(ev);
				if (item && !(PLATFORM_TOKEN_DELISTED && isPlatformToken(item.token))) {
					liveTicker = [item, ...liveTicker].slice(0, 12);
				}
				if (
					ev.eventType === 'launch_registered' ||
					ev.eventType === 'trade' ||
					ev.eventType === 'graduated'
				) {
					void loadFilteredLaunches();
				}
			},
			(connected) => {
				sseConnected = connected;
			}
		);
		return unsubscribe;
	});

	function handleVerifySubmit(event: Event) {
		event.preventDefault();
		verifyError = null;
		const trimmed = verifyInput.trim();
		if (!isAddress(trimmed)) {
			verifyError = 'Enter a valid 0x token address.';
			return;
		}
		void goto(`/token/${wallet.selectedChainId}/${trimmed}`);
	}

	function graduationPct(row: LaunchRow): number {
		const targetEth = row.preset === 0 ? 6n : row.preset === 2 ? 24n : 12n;
		const targetWei = targetEth * 10n ** 18n;
		const raised = parseBigIntSafe(row.eth_raised);
		if (row.graduated) return 100;
		return Math.min(100, Number((raised * 10_000n) / targetWei) / 100);
	}

	function formatFeedEvent(eventType: string): string {
		if (eventType === 'launch_registered') return 'New Launch';
		if (eventType === 'trade') return 'Trade';
		if (eventType === 'graduated') return 'Graduated';
		return eventType.replaceAll('_', ' ');
	}

	// Tokens without a published logo 404 on the logo URL: hide the broken image.
	function hideBrokenLogo(event: Event) {
		(event.currentTarget as HTMLImageElement).style.display = 'none';
	}
</script>

{#if !PLATFORM_TOKEN_DELISTED}
	<!-- Pinned $SAFEST hero -->
	<PlatformTokenHero launches={heroLaunches} />
{/if}
<div class="mb-4">
	<LiveTicker items={tickerItems} launches={heroLaunches} connected={sseConnected} />
</div>

<!-- Hero Banner -->
<section class="rounded-2xl border border-base-300 bg-gradient-to-br from-base-200 via-base-200 to-base-300/60 p-6 sm:p-8">
	<div class="flex flex-col justify-between gap-6 lg:flex-row lg:items-end">
		<div class="max-w-2xl">
			<div class="flex flex-wrap items-center gap-2">
				<span class="badge badge-primary font-mono text-xs font-semibold" title="Chain ID {activeManifest.chainId}">
					{activeChain.name.toUpperCase()} LIVE
				</span>
				<span class="badge badge-outline border-base-content/25 font-mono text-xs">
					NO ADMIN KEYS
				</span>
				<span class="badge badge-outline border-primary/40 font-mono text-xs text-primary">
					8/8 VERIFIED ON {activeExplorerLabel.toUpperCase()} & SOURCIFY
				</span>
				<a
					href="/audit"
					class="badge badge-warning badge-outline font-mono text-xs hover:bg-warning/15"
					data-testid="open-beta-badge"
				>
					V1 OPEN BETA · EXTERNAL AUDIT PENDING
				</a>
			</div>

			<h1 class="mt-3 text-3xl font-bold tracking-tight text-base-content sm:text-4xl">
				Verifiable <span class="text-primary">Rug-Resistant</span> Token Launches
			</h1>
			<p class="mt-2.5 text-sm leading-relaxed text-base-content/75">
				Launch tokens with permanent built-in protections: locked Uniswap V4 liquidity that cannot
				be pulled, a 1% max wallet limit, a 3% max price move per trade, gradual holder unlocks,
				and an automatic treasury with no admin keys. Every rule is verifiable on-chain.
			</p>

			<div class="mt-5 flex flex-wrap items-center gap-3">
				{#if LAUNCHES_PAUSED}
					<button
						type="button"
						class="btn btn-primary btn-sm sm:btn-md font-semibold"
						disabled
						title={LAUNCH_PAUSE_BUTTON_TITLE}
						data-testid="home-launch-btn"
					>
						Launch a Token
					</button>
				{:else}
					<a href="/launch" class="btn btn-primary btn-sm sm:btn-md font-semibold">
						Launch a Token
					</a>
				{/if}
				{#if factoryExplorerUrl}
					<a
						href={`${factoryExplorerUrl}#code`}
						target="_blank"
						rel="noreferrer"
						class="btn btn-ghost btn-sm sm:btn-md border border-base-300 font-mono text-xs"
					>
						View Factory Contract
					</a>
				{/if}
			</div>
		</div>

		<!-- Direct On-Chain Verifier -->
		<form
			onsubmit={handleVerifySubmit}
			class="w-full max-w-md rounded-xl border border-base-300 bg-base-100/80 p-4"
		>
			<label for="token-verify-input" class="block text-xs font-semibold text-base-content">
				Check a Token Address
			</label>
			<p class="mt-0.5 text-[11px] text-base-content/60">
				Check if any token on {chainName(wallet.selectedChainId)} is an official TheSafe.st launch, read live from the blockchain.
			</p>
			<div class="mt-2.5 flex gap-2">
				<input
					id="token-verify-input"
					type="text"
					class="input input-sm input-bordered flex-1 bg-base-200 font-mono text-xs"
					bind:value={verifyInput}
					placeholder="0x... token address"
				/>
				<button type="submit" class="btn btn-primary btn-sm font-mono text-xs">Verify</button>
			</div>
			{#if verifyError}
				<p class="mt-1.5 text-xs text-error">{verifyError}</p>
			{/if}
			<div class="mt-2.5 flex items-center justify-between border-t border-base-300/70 pt-2 text-[11px]">
				<span class="text-base-content/60">Check across all chains or use the public API</span>
				<a href="/verify" class="font-mono font-semibold text-primary hover:underline">
					Full Token Checker &rarr;
				</a>
			</div>
		</form>
	</div>
</section>

<!-- Buyer TLDR (generic: no specific token lockup yet) -->
<div class="mt-6">
	<TldrPanel lockupDays={null} />
</div>

<!-- Explorer Controls -->
<section class="mt-8">
	<div class="flex flex-wrap items-center justify-between gap-3">
		<div class="flex items-center gap-3">
			<h2 class="text-xl font-bold tracking-tight text-base-content">Launched Tokens</h2>
			<span class="badge badge-outline font-mono text-xs {sseConnected ? 'border-primary/40 text-primary' : 'border-base-300 text-base-content/60'}">
				{sseConnected ? 'LIVE UPDATES' : 'AUTO-REFRESH'}
			</span>
		</div>

		<div class="flex flex-wrap items-center gap-2">
			<select
				aria-label="Filter by chain"
				class="select select-xs w-auto border-base-300 bg-base-200 font-mono"
				bind:value={filterChainId}
				onchange={() => void loadFilteredLaunches()}
			>
				<option value="all">All Chains</option>
				{#each SELECTABLE_CHAINS as chain (chain.id)}
					<option value={String(chain.id)}>{chain.name} ({chain.id})</option>
				{/each}
			</select>

			<select
				aria-label="Filter by DEX venue"
				class="select select-xs w-auto border-base-300 bg-base-200 font-mono"
				bind:value={filterVenue}
				onchange={() => void loadFilteredLaunches()}
			>
				<option value="all">All Exchanges</option>
				<option value="0">Uniswap V4</option>
				<option value="1">Uniswap V2</option>
			</select>

			<select
				aria-label="Filter by graduation state"
				class="select select-xs w-auto border-base-300 bg-base-200 font-mono"
				bind:value={filterGraduated}
				onchange={() => void loadFilteredLaunches()}
			>
				<option value="all">All Stages</option>
				<option value="curve">Launch Curve</option>
				<option value="graduated">On Uniswap (Locked LP)</option>
			</select>

			<select
				aria-label="Sort launches"
				class="select select-xs w-auto border-base-300 bg-base-200 font-mono"
				bind:value={sortBy}
				onchange={() => void loadFilteredLaunches()}
			>
				<option value="recent">Sort: Recent</option>
				<option value="volume">Sort: Volume</option>
				<option value="marketcap">Sort: Market cap</option>
			</select>
		</div>
	</div>

	{#if apiError}
		<div class="mt-4 rounded-xl border border-warning/40 bg-warning/10 p-4 text-xs text-warning">
			{apiError}
		</div>
	{/if}

	{#if loading}
		<div class="mt-6 flex items-center justify-center gap-3 rounded-xl border border-base-300 bg-base-200 p-12 text-sm text-base-content/70">
			<span class="loading loading-spinner loading-sm text-primary"></span>
			<span>Loading launched tokens...</span>
		</div>
	{:else if displayLaunches.length === 0}
		<div class="mt-6 rounded-xl border border-dashed border-base-300 bg-base-200/60 p-10 text-center">
			<h3 class="text-base font-semibold text-base-content">No Launched Tokens Yet</h3>
			<p class="mx-auto mt-2 max-w-lg text-xs leading-relaxed text-base-content/70">
				{activeChain.name} is live and verified. Launch the first rug-resistant token to see it
				appear here automatically.
			</p>
			{#if LAUNCHES_PAUSED}
				<button
					type="button"
					class="btn btn-primary btn-sm mt-5 font-semibold"
					disabled
					title={LAUNCH_PAUSE_BUTTON_TITLE}
					data-testid="home-empty-launch-btn"
				>
					Launch First {activeChain.name} Token
				</button>
			{:else}
				<a href="/launch" class="btn btn-primary btn-sm mt-5 font-semibold">
					Launch First {activeChain.name} Token
				</a>
			{/if}
		</div>
	{:else}
		<div class="mt-5 grid gap-4 md:grid-cols-2 lg:grid-cols-3">
			{#each displayLaunches as row (`${row.chain_id}-${row.token}`)}
				<a
					href={`/token/${row.chain_id}/${row.token}`}
					data-testid={isPlatformToken(row.token) ? 'pinned-platform-token' : 'launch-card'}
					class="group flex flex-col justify-between rounded-xl border border-base-300 bg-base-200 p-5 transition hover:border-primary/60 hover:bg-base-200/90"
				>
					<div>
						<div class="flex items-start justify-between gap-2">
							{#if isPlatformToken(row.token)}
								<img
									src="/logo.svg"
									alt=""
									width="40"
									height="40"
									class="h-10 w-10 shrink-0 rounded-lg"
								/>
							{:else}
								<img
									src={tokenLogoUrl(row.chain_id, row.token)}
									alt=""
									width="40"
									height="40"
									class="h-10 w-10 shrink-0 rounded-lg bg-base-300"
									onerror={hideBrokenLogo}
								/>
							{/if}
							<div class="min-w-0 flex-1">
								<div class="truncate text-base font-bold text-base-content group-hover:text-primary">
									{row.name}
								</div>
								<div class="font-mono text-xs text-base-content/65">
									${row.symbol} / {shortenAddress(row.token)}
								</div>
							</div>
							<div class="flex shrink-0 flex-col items-end gap-1">
								<span class="badge badge-sm font-mono {row.graduated ? 'badge-primary' : 'badge-accent'}">
									{row.graduated ? 'SEALED LP' : 'CURVE'}
								</span>
								{#if isPlatformToken(row.token)}
									<span
										class="badge badge-xs badge-outline border-base-content/30 font-mono text-base-content/70"
										data-testid="platform-token-label"
									>
										{PLATFORM_TOKEN_LABEL}
									</span>
								{/if}
							</div>
						</div>

						<div class="mt-3 flex flex-wrap gap-1.5 font-mono text-[11px]">
							<!-- min-w reserves the widest chain name so following badges do not shift. -->
							<span
								class="badge badge-ghost badge-xs inline-flex min-w-[9.5rem] justify-start"
								title="Chain ID {row.chain_id}"
							>
								Chain: {chainName(row.chain_id)}
							</span>
							<span class="badge badge-ghost badge-xs">{venueLabel(row.venue)}</span>
							<span class="badge badge-ghost badge-xs">{presetLabel(row.preset)}</span>
							<span class="badge badge-ghost badge-xs">
								{Math.round(row.lockup_period / 86_400)}d Lock
							</span>
						</div>

						<div class="mt-4">
							<div class="mb-1 flex justify-between font-mono text-[11px] text-base-content/70">
								<span>
									{#if sortBy === 'marketcap'}
										MCap: {formatEth(curveMarketCapWei(row), 2)} ETH
									{:else}
										Raised: {formatEth(row.eth_raised, 3)} ETH
									{/if}
								</span>
								<span>{graduationPct(row).toFixed(1)}%</span>
							</div>
							<progress
								class="progress progress-primary h-1.5 w-full"
								value={graduationPct(row)}
								max="100"
							></progress>
						</div>
					</div>

					<div class="mt-4 flex items-center justify-between border-t border-base-300 pt-3 font-mono text-xs">
						<span class="text-base-content/70">
							Vol: {formatEth(row.volume_eth, 3)} ETH ({row.trade_count} trades)
						</span>
						<span class="text-primary">Trade &amp; Verify &rarr;</span>
					</div>
				</a>
			{/each}
		</div>
	{/if}
</section>

<!-- Live Protocol & Verified Contracts Strip -->
<section class="mt-6 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
	<div class="rounded-xl border border-base-300 bg-base-200 p-4">
		<div class="flex items-center justify-between text-xs text-base-content/65">
			<span>Live Sync Status</span>
			<span class="badge badge-xs font-mono {health?.database === 'connected' ? 'badge-primary' : 'badge-warning'}">
				{health?.database === 'connected' ? 'ONLINE' : 'STANDBY'}
			</span>
		</div>
		<div class="mt-2 font-mono text-lg font-bold text-base-content">
			{#if activeChainSummary?.lastIndexedBlock}
				#{activeChainSummary.lastIndexedBlock.toLocaleString()}
			{:else}
				#{activeManifest.deployedAtBlock.toLocaleString()}
			{/if}
		</div>
		<div class="mt-0.5 text-[11px] text-base-content/60">
			Latest {activeChain.name} block synced (launched at #{activeManifest.deployedAtBlock.toLocaleString()})
		</div>
	</div>

	<div class="rounded-xl border border-base-300 bg-base-200 p-4">
		<div class="text-xs text-base-content/65">Token Factory (No Admin Keys)</div>
		{#if factoryExplorerUrl}
			<a
				href={`${factoryExplorerUrl}#code`}
				target="_blank"
				rel="noreferrer"
				class="mt-2 block font-mono text-sm font-semibold text-primary hover:underline"
			>
				{shortenAddress(activeManifest.contracts.tokenFactory, 10, 8)}
			</a>
		{:else}
			<div class="mt-2 font-mono text-sm font-semibold text-primary">
				{shortenAddress(activeManifest.contracts.tokenFactory, 10, 8)}
			</div>
		{/if}
		<div class="mt-1 text-[11px] text-base-content/60">
			Verified on {activeExplorerLabel} & Sourcify
		</div>
	</div>

	<div class="rounded-xl border border-base-300 bg-base-200 p-4">
		<div class="text-xs text-base-content/65">Official Token Registry</div>
		{#if registryExplorerUrl}
			<a
				href={`${registryExplorerUrl}#code`}
				target="_blank"
				rel="noreferrer"
				class="mt-2 block font-mono text-sm font-semibold text-primary hover:underline"
			>
				{shortenAddress(activeManifest.contracts.siblingRegistry, 10, 8)}
			</a>
		{:else}
			<div class="mt-2 font-mono text-sm font-semibold text-primary">
				{shortenAddress(activeManifest.contracts.siblingRegistry, 10, 8)}
			</div>
		{/if}
		<div class="mt-1 text-[11px] text-base-content/60">Permanent list of every official launch</div>
	</div>

	<div class="rounded-xl border border-base-300 bg-base-200 p-4">
		<div class="text-xs text-base-content/65">Uniswap V4 Safety Hook</div>
		{#if hookExplorerUrl}
			<a
				href={`${hookExplorerUrl}#code`}
				target="_blank"
				rel="noreferrer"
				class="mt-2 block font-mono text-sm font-semibold text-primary hover:underline"
			>
				{shortenAddress(activeManifest.contracts.safeSuperHook, 10, 8)}
			</a>
		{:else}
			<div class="mt-2 font-mono text-sm font-semibold text-primary">
				{shortenAddress(activeManifest.contracts.safeSuperHook, 10, 8)}
			</div>
		{/if}
		<div class="mt-1 text-[11px] text-base-content/60">Enforces fees and the 3% trade limit</div>
	</div>
</section>

<!-- Live SSE Activity Feed -->
{#if recentEvents.length > 0}
	<section class="mt-8 rounded-xl border border-base-300 bg-base-200 p-5">
		<div class="flex items-center justify-between">
			<h2 class="text-sm font-semibold uppercase tracking-wider text-base-content/80">
				Live Activity Feed
			</h2>
			<span class="font-mono text-xs text-primary">{recentEvents.length} recent events</span>
		</div>
		<ul class="mt-3 divide-y divide-base-300/70 font-mono text-xs">
			{#each recentEvents as ev, idx (`${ev.txHash ?? idx}-${ev.eventType}`)}
				<li class="flex flex-wrap items-center justify-between gap-2 py-2">
					<div class="flex items-center gap-2">
						<span class="badge badge-xs badge-primary badge-outline">{formatFeedEvent(ev.eventType)}</span>
						<span
							class="inline-flex min-w-[9.5rem] justify-start text-base-content/70"
							title="Chain ID {ev.chainId}"
						>
							Chain: {chainName(ev.chainId)}
						</span>
						{#if ev.token}
							<a href={`/token/${ev.chainId}/${ev.token}`} class="text-primary hover:underline">
								{shortenAddress(ev.token)}
							</a>
						{/if}
					</div>
					<span class="text-base-content/55">Block #{ev.blockNumber}</span>
				</li>
			{/each}
		</ul>
	</section>
{/if}
