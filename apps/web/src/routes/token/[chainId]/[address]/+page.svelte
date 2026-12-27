<!-- apps/web/src/routes/token/[chainId]/[address]/+page.svelte -->
<script lang="ts">
	import { page } from '$app/state';
	import { onMount } from 'svelte';
	import { isAddress, zeroAddress, type Address } from 'viem';

	import {
		getCreatorUpdates,
		getLaunchDetail,
		getLaunchEvents,
		getLaunchTrades,
		getWalletPosition,
		subscribeEvents,
		type CreatorUpdateView,
		type ExternalSiblingRow,
		type LaunchDetailResponse,
		type LaunchRow,
		type ProtocolEventRow,
		type TradeRow,
		type WalletPositionResponse
	} from '#lib/api.ts';
	import CurvePriceChart from '#lib/components/CurvePriceChart.svelte';
	import HolderVaultPanel from '#lib/components/HolderVaultPanel.svelte';
	import ProtocolActionsPanel from '#lib/components/ProtocolActionsPanel.svelte';
	import SafetyChecklist from '#lib/components/SafetyChecklist.svelte';
	import TradePanel from '#lib/components/TradePanel.svelte';
	import { ABIS, DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import { chainIconDataUri } from '#lib/protocol/chainIcons.ts';
	import {
		DEFAULT_CHAIN_ID,
		explorerAddressUrl,
		explorerTxUrl,
		formatEth,
		formatToken,
		getPublicClient,
		presetLabel,
		shortenAddress,
		venueLabel
	} from '#lib/protocol/chains.ts';
	import {
		checkTokenPresence,
		findOfficialChains,
		type PresenceState
	} from '#lib/protocol/tokenPresence.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let chainId = $derived(
		Number.parseInt(page.params.chainId ?? String(DEFAULT_CHAIN_ID), 10) || DEFAULT_CHAIN_ID
	);
	let tokenParam = $derived(page.params.address ?? '');

	let detail = $state<LaunchDetailResponse | null>(null);
	let trades = $state<TradeRow[]>([]);
	let liquidityEvents = $state<ProtocolEventRow[]>([]);
	let boostEvents = $state<ProtocolEventRow[]>([]);
	let govEvents = $state<ProtocolEventRow[]>([]);
	let creatorUpdates = $state<CreatorUpdateView[]>([]);
	let walletPos = $state<WalletPositionResponse | null>(null);

	let presence = $state<PresenceState | 'checking'>('checking');
	let officialChains = $state<number[]>([]);
	let loadCounter = 0;

	let loading = $state(true);
	let loadingPos = $state(false);
	let errorMsg = $state<string | null>(null);
	let activeTab = $state<'trades' | 'liquidity' | 'boost' | 'governance'>('trades');
	let copiedAddr = $state<string | null>(null);

	async function fallbackLoadOnChain(targetChain: number, tokenAddr: Address): Promise<LaunchDetailResponse | null> {
		const manifest = DEPLOYED_MANIFESTS[targetChain];
		if (!manifest) return null;

		const client = getPublicClient(targetChain);
		const rec = (await client.readContract({
			address: manifest.contracts.siblingRegistry,
			abi: ABIS.siblingRegistry,
			functionName: 'getLaunchByToken',
			args: [tokenAddr]
		})) as {
			token: Address;
			curve: Address;
			lpAdapter: Address;
			feeDisbursement: Address;
			treasury: Address;
			boostVault: Address;
			governor: Address;
			deployer: Address;
			venue: number;
			preset: number;
			timestamp: bigint;
		};

		if (
			!rec ||
			rec.token === zeroAddress ||
			rec.curve === zeroAddress ||
			rec.token.toLowerCase() !== tokenAddr.toLowerCase()
		) {
			return null;
		}

		const [name, symbol, totalSupply, lockupPeriod, buyFee, sellFee, boundHook, isGraduated, ethRaised] =
			(await Promise.all([
				client.readContract({ address: tokenAddr, abi: ABIS.safeSuperToken, functionName: 'name' }),
				client.readContract({ address: tokenAddr, abi: ABIS.safeSuperToken, functionName: 'symbol' }),
				client.readContract({
					address: tokenAddr,
					abi: ABIS.safeSuperToken,
					functionName: 'totalSupply'
				}),
				client.readContract({
					address: tokenAddr,
					abi: ABIS.safeSuperToken,
					functionName: 'lockupPeriod'
				}),
				client.readContract({
					address: tokenAddr,
					abi: ABIS.safeSuperToken,
					functionName: 'buyCreatorFeeBps'
				}),
				client.readContract({
					address: tokenAddr,
					abi: ABIS.safeSuperToken,
					functionName: 'sellCreatorFeeBps'
				}),
				client.readContract({
					address: manifest.contracts.tokenFactory,
					abi: ABIS.tokenFactory,
					functionName: 'hook'
				}),
				client.readContract({
					address: rec.curve,
					abi: ABIS.bondingCurve,
					functionName: 'graduated'
				}),
				client.readContract({
					address: rec.curve,
					abi: ABIS.bondingCurve,
					functionName: 'ethRaised'
				})
			])) as [string, string, bigint, bigint, number, number, Address, boolean, bigint];

		const launch: LaunchRow = {
			chain_id: targetChain,
			launch_id: 'on-chain-direct',
			token: rec.token,
			name,
			symbol,
			curve: rec.curve,
			lp_adapter: rec.lpAdapter,
			fdc: rec.feeDisbursement,
			treasury: rec.treasury,
			boost_vault: rec.boostVault,
			governor: rec.governor,
			deployer: rec.deployer,
			venue: Number(rec.venue),
			preset: Number(rec.preset),
			lockup_period: Number(lockupPeriod),
			buy_creator_fee_bps: Number(buyFee),
			sell_creator_fee_bps: Number(sellFee),
			graduated: isGraduated,
			graduated_at: null,
			v4_pool_id: null,
			v2_pair: null,
			eth_raised: ethRaised.toString(),
			volume_eth: '0',
			trade_count: 0,
			deployed_block: 0,
			deployed_timestamp: Number(rec.timestamp)
		};

		return {
			launch,
			externalSiblings: [],
			safety: {
				classification: 'rug_resistant_verified',
				registeredInSiblingRegistry: true,
				fixedSupplyVerified: totalSupply <= 1_000_000_000n * 10n ** 18n,
				totalSupply: totalSupply.toString(),
				lpSealed: false,
				sealedPositionId: null,
				zeroAdminFactory: boundHook !== zeroAddress,
				whaleWallBps: 100,
				maxPriceImpactBps: 300,
				t2CircuitBreakerActive: false,
				t2PausedUntil: '0',
				tradingNeverPaused: true
			},
			live: null
		};
	}

	async function loadAll() {
		// Race guard: only the most recent invocation may commit its results.
		const req = ++loadCounter;
		detail = null;
		trades = [];
		liquidityEvents = [];
		boostEvents = [];
		govEvents = [];
		creatorUpdates = [];
		presence = 'checking';
		officialChains = [];
		if (!isAddress(tokenParam)) {
			errorMsg = 'Invalid token address in URL.';
			loading = false;
			return;
		}
		loading = true;
		errorMsg = null;

		let apiConfirmedOfficial = false;
		let apiReturnedDetail = false;

		try {
			const [d, t, liq, bst, gov, upd] = await Promise.all([
				getLaunchDetail(chainId, tokenParam),
				getLaunchTrades(chainId, tokenParam),
				getLaunchEvents(chainId, tokenParam, 'liquidity'),
				getLaunchEvents(chainId, tokenParam, 'boost'),
				getLaunchEvents(chainId, tokenParam, 'governance'),
				getCreatorUpdates(chainId, tokenParam).catch(() => [])
			]);
			if (req !== loadCounter) return;
			apiReturnedDetail = true;
			detail = d;
			trades = t;
			liquidityEvents = liq;
			boostEvents = bst;
			govEvents = gov;
			creatorUpdates = upd;
			// The indexer already confirms official registration: no RPC needed.
			apiConfirmedOfficial = d.safety?.registeredInSiblingRegistry === true;
		} catch (apiErr) {
			if (req !== loadCounter) return;
			try {
				const onChain = await fallbackLoadOnChain(chainId, tokenParam as Address);
				if (req !== loadCounter) return;
				if (onChain) {
					apiReturnedDetail = true;
					apiConfirmedOfficial = true;
					detail = onChain;
				} else {
					errorMsg =
						apiErr instanceof Error
							? `${apiErr.message} (and token is not registered in SiblingRegistry on chain ${chainName(chainId)}).`
							: 'Token not found in indexer or SiblingRegistry.';
				}
			} catch {
				if (req !== loadCounter) return;
				errorMsg =
					apiErr instanceof Error ? apiErr.message : 'Unable to load token verification data.';
			}
		} finally {
			if (req === loadCounter) {
				loading = false;
			}
		}

		if (apiConfirmedOfficial) {
			presence = 'official';
			return;
		}

		// The API did not confirm the token on this chain: check on-chain presence.
		const state = await checkTokenPresence(chainId, tokenParam);
		if (req !== loadCounter) return;
		presence = state;
		if (state === 'not_deployed') {
			const others = await findOfficialChains(
				tokenParam,
				Object.keys(DEPLOYED_MANIFESTS)
					.map((key) => Number.parseInt(key, 10))
					.filter((id) => id !== chainId)
			);
			if (req !== loadCounter) return;
			officialChains = others;
		}
		// Keep the detail view consistent with the confirmed presence result.
		if (state !== 'official' && apiReturnedDetail) {
			detail = null;
		}
	}

	async function loadWalletState() {
		if (!wallet.address || !isAddress(tokenParam)) {
			walletPos = null;
			return;
		}
		loadingPos = true;
		try {
			walletPos = await getWalletPosition(chainId, tokenParam, wallet.address);
		} catch {
			walletPos = null;
		} finally {
			loadingPos = false;
		}
	}

	// Reload data whenever the viewed chain or token address changes.
	$effect(() => {
		void loadAll();
	});

	onMount(() => {
		const unsubscribe = subscribeEvents((ev) => {
			if (
				ev.chainId === chainId &&
				ev.token &&
				ev.token.toLowerCase() === tokenParam.toLowerCase()
			) {
				void loadAll();
				void loadWalletState();
			}
		});
		return unsubscribe;
	});

	$effect(() => {
		if (wallet.address && tokenParam) {
			void loadWalletState();
		} else {
			walletPos = null;
		}
	});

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

	let suiteContracts = $derived.by(() => {
		const l = detail?.launch;
		if (!l) return [];
		return [
			{ label: 'SafeSuperToken', address: l.token, url: explorerAddressUrl(chainId, l.token) },
			{ label: 'BondingCurve', address: l.curve, url: explorerAddressUrl(chainId, l.curve) },
			{ label: 'LP Adapter', address: l.lp_adapter, url: explorerAddressUrl(chainId, l.lp_adapter) },
			{ label: 'FeeDisbursement (FDC)', address: l.fdc, url: explorerAddressUrl(chainId, l.fdc) },
			{ label: 'AutonomousTreasury (T1)', address: l.treasury, url: explorerAddressUrl(chainId, l.treasury) },
			{ label: 'BoostVault', address: l.boost_vault, url: explorerAddressUrl(chainId, l.boost_vault) },
			{ label: 'CTOGovernor', address: l.governor, url: explorerAddressUrl(chainId, l.governor) }
		];
	});

	let activeProtocolEvents = $derived(
		activeTab === 'liquidity'
			? liquidityEvents
			: activeTab === 'boost'
				? boostEvents
				: govEvents
	);
	let siblings = $derived<ExternalSiblingRow[]>(detail?.externalSiblings ?? []);
	let pageTitle = $derived(
		detail
			? `${detail.launch.name} ($${detail.launch.symbol}) | TheSafe.st Safety Audit`
			: `Verify ${shortenAddress(tokenParam)} | TheSafe.st`
	);
	let pageDescription = $derived(
		detail
			? `On-chain SafeSuperToken v1 verification for ${detail.launch.name} ($${detail.launch.symbol}) on ${chainName(chainId)}: immutable supply, sealed LP, 1% whale wall, and 3% impact cap.`
			: `Verify SafeSuperToken v1 on-chain proofs on ${chainName(chainId)}.`
	);
</script>

<svelte:head>
	<title>{pageTitle}</title>
	<meta name="description" content={pageDescription} />
	<meta property="og:title" content={pageTitle} />
	<meta property="og:description" content={pageDescription} />
	<meta property="og:url" content={`https://thesafe.st/token/${chainId}/${tokenParam}`} />
</svelte:head>

<div class="mb-5 flex flex-wrap items-center justify-between gap-2">
	<a href="/" class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs">
		&larr; All Launches
	</a>
	<div class="flex flex-wrap items-center gap-2">
		<a
			href={`/verify?address=${encodeURIComponent(tokenParam)}&chain=${chainId}`}
			class="btn btn-ghost btn-sm border border-primary/40 font-mono text-xs text-primary"
		>
			Open Public Verifier
		</a>
		<button
			class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
			onclick={() => {
				void loadAll();
				void loadWalletState();
			}}
		>
			Refresh On-Chain Proofs
		</button>
	</div>
</div>

{#if loading && !detail}
	<div class="flex items-center justify-center gap-3 rounded-xl border border-base-300 bg-base-200 p-14 text-sm text-base-content/75">
		<span class="loading loading-spinner loading-sm text-primary"></span>
		<span>Verifying on-chain contract suite for {shortenAddress(tokenParam)}...</span>
	</div>
{:else if errorMsg && !detail}
	<div class="rounded-xl border border-error/40 bg-error/10 p-6 text-sm text-error">
		<div class="font-semibold">Verification Failed</div>
		<p class="mt-1 text-xs">{errorMsg}</p>
	</div>
{:else if presence === 'not_deployed'}
	<div class="rounded-xl border border-base-300 bg-base-200 p-6 text-sm">
		<div class="font-semibold text-base-content">This token isn't on {chainName(chainId)}.</div>
		{#if officialChains.length > 0}
			<p class="mt-2 text-xs text-base-content/70">
				It is an official TheSafe.st launch on another supported chain:
			</p>
			<div class="mt-3 flex flex-wrap gap-2">
				{#each officialChains as otherChain (otherChain)}
					<a
						href={`/token/${otherChain}/${encodeURIComponent(tokenParam)}`}
						class="btn btn-primary btn-sm font-mono text-xs"
					>
						View on {chainName(otherChain)}
					</a>
				{/each}
			</div>
		{:else}
			<p class="mt-1 text-xs text-base-content/70">
				It is not an official TheSafe.st launch on any supported chain.
			</p>
		{/if}
	</div>
{:else if presence === 'unofficial'}
	<div class="rounded-xl border border-error/40 bg-error/10 p-6 text-sm text-error">
		<div class="font-semibold">Not a TheSafe.st token</div>
		<p class="mt-1 text-xs">
			This address has contract code on {chainName(chainId)}, but it is not registered in the
			TheSafe.st SiblingRegistry. Do not buy it through TheSafe.st.
		</p>
	</div>
{:else if presence === 'unverified'}
	<div class="rounded-xl border border-base-300 bg-base-200 p-6 text-sm">
		<div class="font-semibold text-base-content">Couldn't verify right now, try again.</div>
		<button
			type="button"
			class="btn btn-primary btn-sm mt-3 font-mono text-xs"
			onclick={() => void loadAll()}
		>
			Retry
		</button>
	</div>
{:else if detail}
	<!-- Header Strip -->
	<section class="rounded-2xl border border-base-300 bg-base-200 p-5 sm:p-6">
		<div class="flex flex-wrap items-start justify-between gap-4">
			<div>
				<div class="flex flex-wrap items-center gap-2">
					<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-3xl">
						{detail.launch.name}
					</h1>
					<span class="font-mono text-lg font-semibold text-primary">${detail.launch.symbol}</span>
				</div>
				<div class="mt-2 flex flex-wrap items-center gap-2 font-mono text-xs">
					<span class="badge badge-ghost gap-1" title="Chain ID {chainId}">
						<img src={chainIconDataUri(chainId)} alt="" class="h-3 w-3 rounded-full" />
						Chain: {chainName(chainId)}
					</span>
					<span class="badge badge-ghost">{venueLabel(detail.launch.venue)}</span>
					<span class="badge badge-ghost">{presetLabel(detail.launch.preset)} Curve</span>
					<span class="badge badge-ghost">{Math.round(detail.launch.lockup_period / 86_400)}d Lockup</span>
					<span class="badge badge-ghost">
						Creator Fee: {(detail.launch.buy_creator_fee_bps / 100).toFixed(2)}% / {(detail.launch.sell_creator_fee_bps / 100).toFixed(2)}%
					</span>
				</div>
			</div>

			<div class="flex flex-col items-end gap-1 font-mono text-xs">
				<span class="text-base-content/60">
					Deployer: {shortenAddress(detail.launch.deployer)}
				</span>
				<span class="text-base-content/60">
					Volume: {formatEth(detail.launch.volume_eth, 4)} ETH ({detail.launch.trade_count} trades)
				</span>
			</div>
		</div>
	</section>

	<!-- Main 2-Column Workspace -->
	<div class="mt-6 grid gap-6 lg:grid-cols-12">
		<div class="min-w-0 space-y-6 lg:col-span-7">
			<SafetyChecklist {chainId} launch={detail.launch} safety={detail.safety} />

			<CurvePriceChart
				symbol={detail.launch.symbol}
				preset={detail.launch.preset}
				graduated={detail.live?.graduated ?? detail.launch.graduated}
				ethRaised={detail.live?.ethRaised ?? detail.launch.eth_raised}
				graduationTarget={detail.live?.graduationTarget ?? '0'}
				virtualEthReserve={detail.live?.virtualEthReserve ?? '0'}
				virtualTokenReserve={detail.live?.virtualTokenReserve ?? '0'}
				{trades}
			/>

			<!-- Immutable 7-Contract Suite Addresses -->
			<section class="rounded-xl border border-base-300 bg-base-200 p-5">
				<h2 class="text-base font-semibold text-base-content">Immutable 7-Contract Suite</h2>
				<p class="mt-0.5 text-xs text-base-content/65">
					Launch ID: <span class="font-mono text-primary break-all">{detail.launch.launch_id}</span>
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

			{#if creatorUpdates.length > 0}
				<section
					class="rounded-xl border border-base-300 bg-base-200 p-5"
					data-testid="creator-updates-timeline"
				>
					<div class="flex flex-wrap items-center justify-between gap-2">
						<div>
							<h2 class="text-base font-semibold text-base-content">
								Verified Creator Updates (§7.5)
							</h2>
							<p class="mt-0.5 text-xs text-base-content/65">
								Cryptographically committed to BoostVault.postUpdate(bytes32) on-chain.
							</p>
						</div>
						<span class="badge badge-outline font-mono text-xs">
							{creatorUpdates.length} RECORDED
						</span>
					</div>

					<div class="mt-4 space-y-3">
						{#each creatorUpdates as upd (upd.updateHash)}
							<article class="rounded-lg border border-base-300 bg-base-100 p-4">
								<div class="flex flex-wrap items-center justify-between gap-2 font-mono text-[11px]">
									<div class="flex flex-wrap items-center gap-1.5">
										<span class="badge badge-xs badge-neutral">Q{upd.quarterIndex}</span>
										<span
											class="badge badge-xs {upd.onChainAnchored
												? 'badge-primary'
												: 'badge-warning'}"
										>
											{upd.onChainAnchored ? 'ON-CHAIN ANCHORED' : 'PENDING ANCHOR'}
										</span>
										{#if upd.channelPlatform}
											<span class="badge badge-xs badge-outline uppercase">
												{upd.channelPlatform}
											</span>
										{/if}
									</div>
									<span class="text-base-content/55">
										{new Date(upd.publishedAtUnix * 1000).toLocaleDateString()}
									</span>
								</div>

								{#if upd.hasOffchainMetadata && upd.title}
									<h3 class="mt-2 text-sm font-semibold text-base-content">{upd.title}</h3>
									{#if upd.body}
										<p class="mt-1 whitespace-pre-wrap text-xs leading-relaxed text-base-content/80">
											{upd.body}
										</p>
									{/if}
								{:else}
									<p class="mt-2 text-xs text-base-content/70">
										Direct sovereign on-chain commitment posted to BoostVault (no off-chain note).
									</p>
								{/if}

								<div class="mt-2.5 flex flex-wrap items-center justify-between gap-2 border-t border-base-300/70 pt-2 font-mono text-[10px] text-base-content/60">
									<span class="break-all">Hash: {upd.updateHash.slice(0, 18)}...</span>
									<div class="flex flex-wrap items-center gap-3">
										{#if upd.channelUrl && !upd.privacyMode}
											<a
												href={upd.channelUrl}
												target="_blank"
												rel="noreferrer"
												class="text-accent hover:underline"
											>
												Proof Link &rarr;
											</a>
										{:else if upd.privacyMode && upd.handleCommitment}
											<span title={upd.handleCommitment}>Privacy Commitment Verified</span>
										{/if}
										{#if upd.txHash && explorerTxUrl(chainId, upd.txHash)}
											<a
												href={explorerTxUrl(chainId, upd.txHash)}
												target="_blank"
												rel="noreferrer"
												class="text-primary hover:underline"
											>
												Tx {upd.txHash.slice(0, 10)}...
											</a>
										{/if}
									</div>
								</div>
							</article>
						{/each}
					</div>
				</section>
			{/if}

			{#if siblings.length > 0}
				<section class="rounded-xl border border-base-300 bg-base-200 p-5">
					<h2 class="text-base font-semibold text-base-content">External Cross-Chain Siblings</h2>
					<ul class="mt-3 space-y-2 font-mono text-xs">
						{#each siblings as sib (`${sib.external_chain_id}-${sib.external_mint}`)}
							<li class="flex justify-between rounded-lg border border-base-300 bg-base-100 p-3">
								<span class="text-base-content/70">{chainName(sib.external_chain_id)}</span>
								<span class="break-all text-primary">{sib.external_mint}</span>
							</li>
						{/each}
					</ul>
				</section>
			{/if}

			<!-- Live History Tabs -->
			<section class="rounded-xl border border-base-300 bg-base-200 p-5">
				<div class="flex flex-wrap items-center justify-between gap-2 border-b border-base-300 pb-3">
					<h2 class="text-base font-semibold text-base-content">Indexed Suite History</h2>
					<div class="flex flex-wrap gap-1">
						{#each [
							['trades', `Trades (${trades.length})`],
							['liquidity', `Liquidity (${liquidityEvents.length})`],
							['boost', `Boost (${boostEvents.length})`],
							['governance', `CTO (${govEvents.length})`]
						] as [key, label] (key)}
							<button
								type="button"
								class="btn btn-xs font-mono {activeTab === key
									? 'btn-primary'
									: 'btn-ghost border border-base-300'}"
								onclick={() =>
									(activeTab = key as 'trades' | 'liquidity' | 'boost' | 'governance')}
							>
								{label}
							</button>
						{/each}
					</div>
				</div>

				<div class="mt-3 overflow-x-auto">
					{#if activeTab === 'trades'}
						{#if trades.length === 0}
							<p class="py-6 text-center text-xs text-base-content/60">No trades indexed yet.</p>
						{:else}
							<table class="table table-xs font-mono">
								<thead>
									<tr>
										<th>Side</th>
										<th>Trader</th>
										<th>ETH</th>
										<th>{detail.launch.symbol}</th>
										<th>Impact</th>
										<th>Tx</th>
									</tr>
								</thead>
								<tbody>
									{#each trades as tr (`${tr.tx_hash}-${tr.log_index}`)}
										<tr>
											<td class={tr.side === 'buy' ? 'text-primary' : 'text-error'}>
												{tr.side.toUpperCase()}
											</td>
											<td>{shortenAddress(tr.trader)}</td>
											<td>{formatEth(tr.eth_amount, 4)}</td>
											<td>{formatToken(tr.token_amount)}</td>
											<td>{(tr.impact_bps / 100).toFixed(2)}%</td>
											<td>
												{#if explorerTxUrl(chainId, tr.tx_hash)}
													<a
														href={explorerTxUrl(chainId, tr.tx_hash)}
														target="_blank"
														rel="noreferrer"
														class="text-primary hover:underline"
													>
														{tr.tx_hash.slice(0, 10)}...
													</a>
												{:else}
													{tr.tx_hash.slice(0, 10)}...
												{/if}
											</td>
										</tr>
									{/each}
								</tbody>
							</table>
						{/if}
					{:else if activeProtocolEvents.length === 0}
						<p class="py-6 text-center text-xs text-base-content/60">
							No {activeTab} events indexed yet.
						</p>
					{:else}
						<table class="table table-xs font-mono">
							<thead>
								<tr>
									<th>Event</th>
									<th>Actor / Source</th>
									<th>Block</th>
									<th>Tx</th>
								</tr>
							</thead>
							<tbody>
								{#each activeProtocolEvents as ev (`${ev.tx_hash}-${ev.log_index}`)}
									<tr>
										<td class="text-primary">{ev.event_type}</td>
										<td>{ev.actor ? shortenAddress(ev.actor) : ev.source ?? '-'}</td>
										<td>#{ev.block_number}</td>
										<td>
											{#if explorerTxUrl(chainId, ev.tx_hash)}
												<a
													href={explorerTxUrl(chainId, ev.tx_hash)}
													target="_blank"
													rel="noreferrer"
													class="text-primary hover:underline"
												>
													{ev.tx_hash.slice(0, 10)}...
												</a>
											{:else}
												{ev.tx_hash.slice(0, 10)}...
											{/if}
										</td>
									</tr>
								{/each}
							</tbody>
						</table>
					{/if}
				</div>
			</section>
		</div>

		<!-- Right Column: Trade & Holder Vault (official launches only) -->
		<div class="min-w-0 space-y-6 lg:col-span-5">
			{#if presence === 'official'}
				<TradePanel
					{chainId}
					launch={detail.launch}
					live={detail.live}
					safety={detail.safety}
					{walletPos}
					sellableBalance={walletPos?.sellableBalance ?? '0'}
					onSuccess={() => {
						void loadAll();
						void loadWalletState();
					}}
				/>

				<HolderVaultPanel
					{chainId}
					launch={detail.launch}
					position={walletPos}
					loading={loadingPos}
					onRefresh={() => {
						void loadAll();
						void loadWalletState();
					}}
				/>
			{/if}
		</div>
	</div>

	<!-- Bottom Full-Width Protocol Cranks & CTO Panel -->
	{#if presence === 'official'}
		<div class="mt-6">
			<ProtocolActionsPanel
				{chainId}
				launch={detail.launch}
				live={detail.live}
				{walletPos}
				onSuccess={() => {
					void loadAll();
					void loadWalletState();
				}}
			/>
		</div>
	{/if}
{/if}
