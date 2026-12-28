<!-- apps/web/src/routes/verify/+page.svelte -->
<script lang="ts">
	import { page } from '$app/state';
	import { onMount } from 'svelte';
	import { isAddress } from 'viem';

	import {
		API_BASE_URL,
		verifyTokenAcrossChains,
		verifyTokenOnChain,
		type ChainVerifyResponse,
		type CrossChainVerifyResponse
	} from '#lib/api.ts';
	import { DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import {
		DEFAULT_CHAIN_ID,
		formatEth,
		formatToken,
		SELECTABLE_CHAINS,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';

	const GENESIS_MAINNET_TOKEN = '0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D';
	const EXAMPLE_UNOFFICIAL_TOKEN = '0x000000000000000000000000000000000000dEaD';

	const selectableChainIds = new Set(SELECTABLE_CHAINS.map((c) => c.id));

	const CHAIN_OPTIONS = [
		{ value: 'all', label: 'All Mainnet Chains (Cross-Chain)' },
		...SELECTABLE_CHAINS.map((chain) => ({
			value: String(chain.id),
			label: `${chain.name} (${DEPLOYED_MANIFESTS[chain.id] ? 'Live' : 'Pre-Launch'})`
		}))
	];

	let addressInput = $state('');
	let selectedChain = $state<string>(String(DEFAULT_CHAIN_ID));
	let loading = $state(false);
	let errorMsg = $state<string | null>(null);
	let singleResult = $state<ChainVerifyResponse | null>(null);
	let crossResult = $state<CrossChainVerifyResponse | null>(null);
	let focusedChainId = $state<number | null>(null);
	let copiedKey = $state<string | null>(null);

	let visibleCrossResults = $derived.by(() => {
		if (!crossResult) return [];
		const filtered = crossResult.results.filter((r) => selectableChainIds.has(r.chainId));
		return filtered.length > 0 ? filtered : crossResult.results;
	});

	let visibleCrossVerifiedCount = $derived(
		visibleCrossResults.filter((r) => r.verified).length
	);

	let activeResult = $derived.by<ChainVerifyResponse | null>(() => {
		if (singleResult) return singleResult;
		if (!crossResult) return null;
		if (focusedChainId !== null) {
			const match = visibleCrossResults.find((r) => r.chainId === focusedChainId);
			if (match) return match;
		}
		return visibleCrossResults.find((r) => r.verified) ?? visibleCrossResults[0] ?? null;
	});

	let visibleSiblings = $derived(
		(activeResult?.siblings ?? []).filter((sib) => selectableChainIds.has(sib.chainId))
	);

	let rawPayload = $derived<unknown>(singleResult ?? crossResult);

	let activeApiUrl = $derived.by(() => {
		const trimmed = addressInput.trim();
		const fallbackAddr = PLATFORM_TOKEN_DELISTED ? EXAMPLE_UNOFFICIAL_TOKEN : GENESIS_MAINNET_TOKEN;
		const addr = isAddress(trimmed) ? trimmed : fallbackAddr;
		const base = API_BASE_URL.replace(/\/$/, '');
		return selectedChain === 'all'
			? `${base}/api/v1/verify/${addr}`
			: `${base}/api/v1/verify/${selectedChain}/${addr}`;
	});

	let curlSnippet = $derived(`curl -fsS "${activeApiUrl}" | jq .`);

	let suiteContracts = $derived.by(() => {
		const res = activeResult;
		if (!res?.launch) return [];
		const l = res.launch;
		const exp = res.explorerUrl;
		const link = (addr: string) => (exp ? `${exp}/address/${addr}#code` : null);
		const rows = [
			{ label: 'Token Contract (SafeSuperToken)', address: l.token, url: link(l.token) },
			{ label: 'Launch Curve (BondingCurve)', address: l.curve, url: link(l.curve) },
			{ label: 'Locked Liquidity Manager (LP Adapter)', address: l.lpAdapter, url: link(l.lpAdapter) },
			{ label: 'Fee Splitter (FDC)', address: l.feeDisbursement, url: link(l.feeDisbursement) },
			{ label: 'Token Treasury (AutonomousTreasury)', address: l.treasury, url: link(l.treasury) },
			{ label: 'Holder Rewards Vault (BoostVault)', address: l.boostVault, url: link(l.boostVault) },
			{ label: 'Community Takeover Voting (CTOGovernor)', address: l.governor, url: link(l.governor) }
		];
		if (res.registry) {
			rows.push(
				{
					label: 'Official Token Registry (SiblingRegistry)',
					address: res.registry.siblingRegistry,
					url: link(res.registry.siblingRegistry)
				},
				{
					label: 'Token Factory (No Admin Keys)',
					address: res.registry.tokenFactory,
					url: link(res.registry.tokenFactory)
				}
			);
		}
		return rows;
	});

	function syncUrlQuery(addr: string, chain: string) {
		if (typeof window === 'undefined') return;
		const next = new URL(window.location.href);
		next.searchParams.set('address', addr);
		next.searchParams.set('chain', chain);
		window.history.replaceState({}, '', `${next.pathname}${next.search}`);
	}

	async function runVerification(addrRaw: string, chainVal: string, updateUrl = true) {
		const trimmed = addrRaw.trim();
		errorMsg = null;
		if (!isAddress(trimmed)) {
			errorMsg = 'Enter a valid 0x token address (42 characters).';
			return;
		}
		if (updateUrl) {
			syncUrlQuery(trimmed, chainVal);
		}
		loading = true;
		singleResult = null;
		crossResult = null;
		focusedChainId = null;

		try {
			if (chainVal === 'all') {
				crossResult = await verifyTokenAcrossChains(trimmed);
			} else {
				const cid = Number.parseInt(chainVal, 10);
				singleResult = await verifyTokenOnChain(cid, trimmed);
			}
		} catch (err) {
			errorMsg =
				err instanceof Error
					? err.message
					: 'Unable to complete on-chain RPC verification. Retry shortly.';
		} finally {
			loading = false;
		}
	}

	function handleSubmit(event: Event) {
		event.preventDefault();
		void runVerification(addressInput, selectedChain);
	}

	function runPreset(address: string, chain: string) {
		addressInput = address;
		selectedChain = chain;
		void runVerification(address, chain);
	}

	async function copyText(key: string, value: string) {
		try {
			await navigator.clipboard.writeText(value);
			copiedKey = key;
			setTimeout(() => {
				if (copiedKey === key) copiedKey = null;
			}, 1500);
		} catch {
			// Clipboard unavailable.
		}
	}

	function verdictMeta(res: ChainVerifyResponse): {
		title: string;
		badge: string;
		borderClass: string;
		bgClass: string;
		badgeClass: string;
	} {
		if (res.verified && res.classification === 'verified_sibling') {
			return {
				title: 'VERIFIED OFFICIAL SIBLING',
				badge: 'RUG-RESISTANT SUITE CONFIRMED',
				borderClass: 'border-primary/60',
				bgClass: 'bg-primary/10',
				badgeClass: 'badge-primary'
			};
		}
		if (res.classification === 'chain_not_deployed') {
			return {
				title: 'CHAIN PRE-LAUNCH (NOT DEPLOYED)',
				badge: 'V1 OPEN BETA PENDING',
				borderClass: 'border-warning/50',
				bgClass: 'bg-warning/10',
				badgeClass: 'badge-warning'
			};
		}
		if (res.classification === 'rpc_unavailable') {
			return {
				title: 'RPC TEMPORARILY UNAVAILABLE',
				badge: 'RETRY SHORTLY',
				borderClass: 'border-warning/50',
				bgClass: 'bg-warning/10',
				badgeClass: 'badge-warning'
			};
		}
		return {
			title: 'UNOFFICIAL / NOT REGISTERED',
			badge: 'NOT IN SIBLINGREGISTRY',
			borderClass: 'border-error/60',
			bgClass: 'bg-error/10',
			badgeClass: 'badge-error'
		};
	}

	onMount(() => {
		const initialAddress = page.url.searchParams.get('address')?.trim() ?? '';
		const initialChain = page.url.searchParams.get('chain')?.trim() ?? String(DEFAULT_CHAIN_ID);
		if (CHAIN_OPTIONS.some((c) => c.value === initialChain)) {
			selectedChain = initialChain;
		}
		if (initialAddress) {
			addressInput = initialAddress;
			void runVerification(initialAddress, selectedChain, false);
		}
	});
</script>

<svelte:head>
	<title>Public On-Chain Token Verifier | TheSafe.st</title>
	<meta
		name="description"
		content="Verify any SafeSuperToken contract directly against immutable on-chain SiblingRegistry and Multicall3 RPC state with zero database dependency and open CORS."
	/>
</svelte:head>

<!-- Hero & Search Form -->
<section class="rounded-2xl border border-base-300 bg-gradient-to-br from-base-200 via-base-200 to-base-300/60 p-5 sm:p-8">
	<div class="flex flex-wrap items-center gap-2">
		<span class="badge badge-primary font-mono text-xs font-semibold">LIVE BLOCKCHAIN CHECK</span>
		<span class="badge badge-outline border-primary/40 font-mono text-xs text-primary">
			NO DATABASE TRUST
		</span>
		<span class="badge badge-outline border-base-content/25 font-mono text-xs">
			OPEN PUBLIC API
		</span>
		<a
			href="/whitepaper#8-7-sibling-registry-and-anti-impersonation-added-2026-12-03"
			class="badge badge-outline border-base-content/25 font-mono text-xs hover:border-primary hover:text-primary"
		>
			WHITEPAPER &sect;8.7
		</a>
		<a
			href="/audit"
			class="badge badge-outline border-primary/40 font-mono text-xs text-primary hover:bg-primary/10"
		>
			SECURITY DETAILS (v1.0.0-rc1)
		</a>
	</div>

	<h1 class="mt-3 text-2xl font-bold tracking-tight text-base-content sm:text-4xl">
		Check If a Token Is <span class="text-primary">Official</span>
	</h1>
	<p class="mt-2 max-w-3xl text-sm leading-relaxed text-base-content/75">
		Paste any token address to confirm whether it was launched by the zero-admin TheSafe.st factory
		and registered on-chain. Every check reads straight from the blockchain with zero database
		trust.
	</p>

	<form
		onsubmit={handleSubmit}
		class="mt-6 grid gap-3 rounded-xl border border-base-300 bg-base-100/80 p-4 sm:grid-cols-12"
	>
		<div class="min-w-0 sm:col-span-6">
			<label for="verifier-address-input" class="block text-xs font-semibold text-base-content">
				Token Address
			</label>
			<input
				id="verifier-address-input"
				type="text"
				class="input input-sm input-bordered mt-1.5 w-full bg-base-200 font-mono text-xs"
				bind:value={addressInput}
				placeholder={PLATFORM_TOKEN_DELISTED ? '0x... token address' : GENESIS_MAINNET_TOKEN}
				autocomplete="off"
				spellcheck="false"
			/>
		</div>

		<div class="min-w-0 sm:col-span-4">
			<label for="verifier-chain-select" class="block text-xs font-semibold text-base-content">
				Network
			</label>
			<select
				id="verifier-chain-select"
				class="select select-sm select-bordered mt-1.5 w-full bg-base-200 font-mono text-xs"
				bind:value={selectedChain}
			>
				{#each CHAIN_OPTIONS as opt (opt.value)}
					<option value={opt.value}>{opt.label}</option>
				{/each}
			</select>
		</div>

		<div class="flex items-end sm:col-span-2">
			<button
				type="submit"
				class="btn btn-primary btn-sm w-full font-mono text-xs font-semibold"
				disabled={loading}
			>
				{loading ? 'Checking...' : 'Verify On-Chain'}
			</button>
		</div>

		<div class="flex flex-wrap items-center gap-2 pt-1 text-xs sm:col-span-12">
			<span class="font-mono text-[11px] text-base-content/60">Quick checks:</span>
			{#if !PLATFORM_TOKEN_DELISTED}
				<button
					type="button"
					class="btn btn-ghost btn-xs border border-primary/50 bg-primary/10 font-mono text-[11px] font-semibold text-primary"
					onclick={() => runPreset(GENESIS_MAINNET_TOKEN, '8453')}
				>
					Genesis $SAFEST (Base)
				</button>
				<button
					type="button"
					class="btn btn-ghost btn-xs border border-primary/40 font-mono text-[11px] text-primary"
					onclick={() => runPreset(GENESIS_MAINNET_TOKEN, '4663')}
				>
					Genesis $SAFEST (Robinhood)
				</button>
				<button
					type="button"
					class="btn btn-ghost btn-xs border border-base-300 font-mono text-[11px]"
					onclick={() => runPreset(GENESIS_MAINNET_TOKEN, 'all')}
				>
					Cross-Chain Scan ($SAFEST)
				</button>
			{/if}
			<button
				type="button"
				class="btn btn-ghost btn-xs border border-error/40 font-mono text-[11px] text-error"
				onclick={() =>
					runPreset(EXAMPLE_UNOFFICIAL_TOKEN, selectedChain === 'all' ? '8453' : selectedChain)}
			>
				Unofficial Address (0x...dEaD)
			</button>
		</div>

		{#if errorMsg}
			<p class="text-xs text-error sm:col-span-12">{errorMsg}</p>
		{/if}
	</form>
</section>

{#if loading}
	<div class="mt-6 flex items-center justify-center gap-3 rounded-xl border border-base-300 bg-base-200 p-12 text-sm text-base-content/75">
		<span class="loading loading-spinner loading-sm text-primary"></span>
		<span>Checking token rules live on the blockchain...</span>
	</div>
{/if}

<!-- Cross-Chain Summary Strip -->
{#if crossResult}
	<section
		class="mt-6 rounded-2xl border border-base-300 bg-base-200 p-5"
		data-testid="cross-chain-summary"
	>
		<div class="flex flex-wrap items-center justify-between gap-2">
			<div>
				<h2 class="text-base font-bold text-base-content">Cross-Chain Registry Scan</h2>
				<p class="mt-0.5 font-mono text-xs text-base-content/65 [overflow-wrap:anywhere]">
					{crossResult.address}
				</p>
			</div>
			<span
				class="badge font-mono text-xs font-semibold {visibleCrossVerifiedCount > 0
					? 'badge-primary'
					: 'badge-error'}"
			>
				{visibleCrossVerifiedCount > 0
					? `VERIFIED ON ${visibleCrossVerifiedCount} CHAIN(S)`
					: 'NOT REGISTERED ON ANY CHAIN'}
			</span>
		</div>

		<div class="mt-4 grid gap-3 sm:grid-cols-2">
			{#each visibleCrossResults as item (item.chainId)}
				<button
					type="button"
					class="min-w-0 rounded-xl border p-3.5 text-left transition {activeResult?.chainId ===
					item.chainId
						? 'border-primary bg-base-100'
						: 'border-base-300 bg-base-100/60 hover:border-primary/50'}"
					onclick={() => (focusedChainId = item.chainId)}
					title={`Chain ID ${item.chainId}`}
				>
					<div class="flex items-center justify-between gap-2">
						<span class="font-semibold text-sm text-base-content">{item.chainName}</span>
					</div>
					<div class="mt-2">
						<span
							class="badge badge-xs font-mono {item.verified
								? 'badge-primary'
								: item.classification === 'chain_not_deployed'
									? 'badge-warning'
									: 'badge-error'}"
						>
							{item.verified
								? 'VERIFIED SIBLING'
								: item.classification === 'chain_not_deployed'
									? 'PRE-LAUNCH'
									: 'UNOFFICIAL'}
						</span>
					</div>
					<p class="mt-1.5 text-[11px] text-base-content/65">
						{#if item.launch}
							{item.launch.name} (${item.launch.symbol})
						{:else}
							{item.message}
						{/if}
					</p>
				</button>
			{/each}
		</div>
	</section>
{/if}

<!-- Primary Chain Verification Verdict & Invariant Proofs -->
{#if activeResult}
	{const meta = $derived(verdictMeta(activeResult))}
	<section
		class="mt-6 rounded-2xl border p-5 sm:p-6 {meta.borderClass} {meta.bgClass}"
		data-testid="verify-verdict-card"
	>
		<div class="flex flex-wrap items-start justify-between gap-4">
			<div class="min-w-0 flex-1">
				<div class="flex flex-wrap items-center gap-2">
					<span class="badge font-mono text-xs font-bold {meta.badgeClass}">{meta.badge}</span>
					<span class="badge badge-ghost font-mono text-xs" title="Chain ID {activeResult.chainId}">
						{activeResult.chainName}
					</span>
					<span class="badge badge-outline font-mono text-[11px]">
						{activeResult.source}
					</span>
					{#if activeResult.blockNumber}
						<span class="badge badge-outline font-mono text-[11px]">
							Block #{activeResult.blockNumber.toLocaleString()}
						</span>
					{/if}
				</div>

				<h2 class="mt-3 text-xl font-bold tracking-tight text-base-content sm:text-2xl">
					{meta.title}
					{#if activeResult.launch}
						<span class="ml-1 font-mono text-primary">
							({activeResult.launch.name} / ${activeResult.launch.symbol})
						</span>
					{/if}
				</h2>

				<p class="mt-1.5 text-sm text-base-content/80">{activeResult.message}</p>
				<p class="mt-1 font-mono text-xs text-base-content/65 [overflow-wrap:anywhere]">
					Target: {activeResult.address}
				</p>
			</div>

			<div class="flex flex-wrap items-center gap-2">
				{#if activeResult.verified && activeResult.launch}
					<a
						href={`/token/${activeResult.chainId}/${activeResult.address}`}
						class="btn btn-primary btn-sm font-mono text-xs"
					>
						Open Token Page &rarr;
					</a>
				{/if}
				{#if activeResult.explorerUrl}
					<a
						href={`${activeResult.explorerUrl}/address/${activeResult.address}#code`}
						target="_blank"
						rel="noreferrer"
						class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
					>
						View Verified Code
					</a>
				{/if}
			</div>
		</div>
	</section>

	{#if activeResult.invariants && activeResult.launch}
		{const inv = $derived(activeResult.invariants)}
		{const suite = $derived(activeResult.launch)}

		<!-- On-Chain Safety Invariants Grid -->
		<section class="mt-6 rounded-2xl border border-base-300 bg-base-200 p-5">
			<div class="flex flex-wrap items-center justify-between gap-2">
				<h3 class="text-base font-bold text-base-content">Live On-Chain Safety Checks</h3>
				<span class="font-mono text-xs text-primary">
					{suite.venue} / {suite.preset} Curve
				</span>
			</div>

			<div class="mt-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Official Launch &amp; No Admin Keys</div>
					<div class="mt-1 font-mono text-sm font-bold text-primary">
						{inv.registeredInSiblingRegistry && activeResult.registry?.zeroAdminFactory
							? 'VERIFIED PERMANENT'
							: 'CHECK REQUIRED'}
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						Registered on-chain; rules cannot be edited
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Fixed 1B Supply (No Minting)</div>
					<div class="mt-1 font-mono text-sm font-bold text-primary">
						{inv.fixedSupplyVerified ? formatToken(inv.currentTotalSupply) : 'MISMATCH'}
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						1B per chain, separate markets, no bridge in v1.
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Max Wallet &amp; Trade Size Caps</div>
					<div class="mt-1 font-mono text-sm font-bold text-base-content">
						{(inv.whaleWallBps / 100).toFixed(2)}% Wallet / {(inv.maxPriceImpactBps / 100).toFixed(2)}% Move
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						Opening cap {(inv.openingWalletCapBps / 100).toFixed(2)}% per wallet, {(inv.openingPerBlockCapBps / 100).toFixed(2)}%/block
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Lockup &amp; Creator Fees (ETH)</div>
					<div class="mt-1 font-mono text-sm font-bold text-base-content">
						{Math.round(inv.lockupPeriodSeconds / 86_400)}d Lock / {(inv.buyCreatorFeeBps / 100).toFixed(2)}% / {(inv.sellCreatorFeeBps / 100).toFixed(2)}%
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						Creator fees paid in ETH only, never tokens
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Trading Always Open</div>
					<div class="mt-1 font-mono text-sm font-bold text-primary">
						{inv.buysNeverClosed ? 'BUYS NEVER BLOCKED' : 'UNEXPECTED'}
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						No pause switch or wallet blacklist
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Liquidity &amp; Graduation</div>
					<div class="mt-1 font-mono text-sm font-bold text-base-content">
						{inv.lpSealed ? 'LOCKED LP' : inv.graduated ? 'GRADUATED' : 'LAUNCH CURVE'}
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						{#if inv.sealedPositionId}
							Sealed NFT Position #{inv.sealedPositionId}
						{:else}
							{formatEth(inv.ethRaised, 4)} / {formatEth(inv.graduationTarget, 2)} ETH raised
						{/if}
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Treasury Safety Pause</div>
					<div
						class="mt-1 font-mono text-sm font-bold {inv.t2CircuitBreakerActive
							? 'text-warning'
							: 'text-primary'}"
					>
						{inv.t2CircuitBreakerActive ? 'ACTIVE (1H PAUSE)' : 'NORMAL'}
					</div>
					<div class="mt-1 text-[11px] text-base-content/65">
						Pauses treasury spending only; trading stays open
					</div>
				</div>

				<div class="min-w-0 rounded-xl border border-base-300 bg-base-100 p-3.5">
					<div class="text-[11px] text-base-content/60">Takeover Owner &amp; Fee Payout</div>
					<div class="mt-1 font-mono text-xs font-semibold text-base-content">
						Owner: {shortenAddress(inv.currentOwner)}
					</div>
					<div class="mt-1 font-mono text-[11px] text-base-content/65">
						Payout: {shortenAddress(inv.creatorPayoutAddress)}
					</div>
				</div>
			</div>
		</section>

		<!-- Verified Contract Suite Addresses -->
		<section class="mt-6 rounded-2xl border border-base-300 bg-base-200 p-5">
			<h3 class="text-base font-bold text-base-content">
				All 7 Token Contracts &amp; Official Anchors
			</h3>
			<p class="mt-1 text-xs text-base-content/65">
				Creator: <span class="font-mono text-base-content">{shortenAddress(suite.deployer, 10, 8)}</span>
			</p>
			<div class="mt-4 divide-y divide-base-300/70 font-mono text-xs">
				{#each suiteContracts as row (row.label)}
					<div class="flex flex-wrap items-center justify-between gap-2 py-2.5">
						<span class="text-base-content/75">{row.label}</span>
						<div class="flex min-w-0 flex-wrap items-center gap-2">
							{#if row.url}
								<a
									href={row.url}
									target="_blank"
									rel="noreferrer"
									class="text-primary hover:underline [overflow-wrap:anywhere]"
								>
									{shortenAddress(row.address, 10, 8)}
								</a>
							{:else}
								<span class="[overflow-wrap:anywhere]">{shortenAddress(row.address, 10, 8)}</span>
							{/if}
							<button
								type="button"
								class="btn btn-ghost btn-xs font-mono text-[10px]"
								onclick={() => copyText(row.label, row.address)}
							>
								{copiedKey === row.label ? 'Copied' : 'Copy'}
							</button>
						</div>
					</div>
				{/each}
			</div>
		</section>
	{/if}

	{#if visibleSiblings.length > 0}
		<section class="mt-6 rounded-2xl border border-base-300 bg-base-200 p-5">
			<h3 class="text-base font-bold text-base-content">Other Deployed EVM Chains</h3>
			<div class="mt-3 grid gap-3 sm:grid-cols-2">
				{#each visibleSiblings as sib (sib.chainId)}
					<div class="flex items-center justify-between rounded-xl border border-base-300 bg-base-100 p-3 font-mono text-xs">
						<div>
							<div class="font-semibold text-base-content" title="Chain ID {sib.chainId}">
								{sib.chainName}
							</div>
							<div class="text-[11px] text-base-content/60">{shortenAddress(sib.address)}</div>
						</div>
						<span class="badge badge-xs {sib.verified ? 'badge-primary' : 'badge-ghost'}">
							{sib.verified ? 'VERIFIED' : 'NOT REGISTERED'}
						</span>
					</div>
				{/each}
			</div>
		</section>
	{/if}
{/if}

<!-- Scanner & Wallet Integration Card -->
<section
	class="mt-6 rounded-2xl border border-base-300 bg-base-200 p-5"
	data-testid="scanner-integration-card"
>
	<div class="flex flex-wrap items-center justify-between gap-2">
		<div>
			<h3 class="text-base font-bold text-base-content">
				Developer &amp; Scanner API
			</h3>
			<p class="mt-1 text-xs text-base-content/70">
				Free public JSON endpoints for wallets, bots, and token scanners. No API key required,
				open CORS, read live from the blockchain.
			</p>
		</div>
		<button
			type="button"
			class="btn btn-ghost btn-xs border border-base-300 font-mono"
			onclick={() => copyText('curl', curlSnippet)}
		>
			{copiedKey === 'curl' ? 'Copied curl' : 'Copy curl'}
		</button>
	</div>

	<pre
		class="mt-3 overflow-x-auto rounded-xl border border-base-300 bg-base-100 p-3.5 font-mono text-xs text-primary"
	><code>{curlSnippet}</code></pre>

	<div class="mt-3 grid gap-2 font-mono text-[11px] text-base-content/70 sm:grid-cols-3">
		<div class="min-w-0 rounded-lg border border-base-300 bg-base-100/70 p-2.5 [overflow-wrap:anywhere]">
			<span class="text-base-content font-semibold">Single-chain:</span>
			GET /api/v1/verify/&#123;chain_id&#125;/&#123;address&#125;
		</div>
		<div class="min-w-0 rounded-lg border border-base-300 bg-base-100/70 p-2.5 [overflow-wrap:anywhere]">
			<span class="text-base-content font-semibold">Cross-chain:</span>
			GET /api/v1/verify/&#123;address&#125;
		</div>
		<a
			href={`${API_BASE_URL.replace(/\/$/, '')}/api/v1/verify/openapi.json`}
			target="_blank"
			rel="noreferrer"
			class="min-w-0 rounded-lg border border-primary/40 bg-base-100/70 p-2.5 text-primary transition hover:border-primary [overflow-wrap:anywhere]"
		>
			<span class="font-semibold">OpenAPI 3.1 Spec:</span>
			GET /api/v1/verify/openapi.json &rarr;
		</a>
	</div>

	<p class="mt-3 text-[11px] text-base-content/60">
		Compliance notice: Tokens verified here are rug-resistant by verifiable on-chain design,
		never risk-free. Market, liquidity, and smart-contract risks remain.
	</p>
</section>

<!-- Collapsible Raw JSON Proof -->
{#if rawPayload}
	<details class="mt-6 rounded-2xl border border-base-300 bg-base-200 p-4">
		<summary class="cursor-pointer font-mono text-xs font-semibold text-base-content">
			View Raw On-Chain Data (JSON)
		</summary>
		<pre
			class="mt-3 max-h-96 overflow-auto rounded-xl border border-base-300 bg-base-100 p-3.5 font-mono text-[11px] text-base-content/85"
		><code>{JSON.stringify(rawPayload, null, 2)}</code></pre>
	</details>
{/if}
