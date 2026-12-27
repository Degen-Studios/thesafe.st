<!-- apps/web/src/routes/launch/+page.svelte -->
<script lang="ts">
	import { isAddress, parseEther, zeroAddress, type Address, type Hex } from 'viem';

	import { ABIS, DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import {
		CURVE_PRESETS,
		explorerAddressUrl,
		explorerTxUrl,
		getChainById,
		getPublicClient,
		presetLabel,
		PROTOCOL_CONSTANTS,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import { buildLaunchReview } from '#lib/protocol/disclosures.ts';
	import LaunchReviewPanel from '#lib/components/LaunchReviewPanel.svelte';
	import TldrPanel from '#lib/components/TldrPanel.svelte';
	import { LAUNCH_PAUSE_BANNER, LAUNCH_PAUSE_BUTTON_TITLE, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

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

	let name = $state('');
	let symbol = $state('');
	let preset = $state<0 | 1 | 2>(1);
	let lockupDays = $state<number>(PROTOCOL_CONSTANTS.defaultLockupDays);
	let buyCreatorFeeBps = $state<number>(PROTOCOL_CONSTANTS.defaultCreatorFeeBps);
	let sellCreatorFeeBps = $state<number>(PROTOCOL_CONSTANTS.defaultCreatorFeeBps);
	let venue = $state<0 | 1>(0);
	let payoutAddress = $state('');
	let initialBuyEth = $state('0');

	let predicted = $state<PredictedSuite | null>(null);
	let predicting = $state(false);
	let nextNonce = $state<bigint>(0n);

	let submitting = $state(false);
	let txHash = $state<Hex | null>(null);
	let deployedToken = $state<Address | null>(null);
	let errorMsg = $state<string | null>(null);

	// Pre-signature review step: the Launch button validates and opens this panel
	// instead of sending the transaction. Confirming runs the launch logic.
	let reviewOpen = $state(false);
	// One entry per acknowledgement checkbox; all three must be ticked to confirm.
	let reviewAcks = $state<boolean[]>([false, false, false]);
	let lastFormSignature = '';

	let chainId = $derived(wallet.selectedChainId);
	let launchTxUrl = $derived(txHash ? explorerTxUrl(chainId, txHash) : null);
	let activeChain = $derived(getChainById(chainId));
	let manifest = $derived(DEPLOYED_MANIFESTS[chainId] ?? null);
	let v2Supported = $derived(
		Boolean(manifest && manifest.chainConfig.v2Factory !== zeroAddress)
	);
	let deployedChainsSummary = $derived(
		Object.values(DEPLOYED_MANIFESTS)
			.map((m) => getChainById(m.chainId).name)
			.join(', ')
	);
	let explorerName = $derived(chainId === 4663 ? 'Blockscout' : 'BaseScan');

	// Auto-populate payout address with connected wallet when empty.
	$effect(() => {
		if (wallet.address && !payoutAddress) {
			payoutAddress = wallet.address;
		}
	});

	// Keep venue pinned to Uniswap V4 on chains where V2 is disabled (e.g. Base Sepolia).
	$effect(() => {
		if (!v2Supported && venue === 1) {
			venue = 0;
		}
	});

	// Live deterministic CREATE2 suite preview via TokenFactory.predictSuite().
	$effect(() => {
		const m = manifest;
		const cleanName = name.trim();
		const cleanSymbol = symbol.trim();
		const deployer = wallet.address ?? zeroAddress;
		const selectedVenue = venue;

		if (!m || !cleanName || !cleanSymbol) {
			predicted = null;
			return;
		}

		let cancelled = false;
		const timer = setTimeout(async () => {
			predicting = true;
			try {
				const client = getPublicClient(m.chainId);
				const nonce = (await client.readContract({
					address: m.contracts.tokenFactory,
					abi: ABIS.tokenFactory,
					functionName: 'deployerNonce',
					args: [deployer]
				})) as bigint;
				const [launchId, suite] = (await client.readContract({
					address: m.contracts.tokenFactory,
					abi: ABIS.tokenFactory,
					functionName: 'predictSuite',
					args: [deployer, nonce, cleanName, cleanSymbol, selectedVenue]
				})) as [
					Hex,
					{
						token: Address;
						curve: Address;
						lpAdapter: Address;
						feeDisbursement: Address;
						treasury: Address;
						boostVault: Address;
						governor: Address;
					}
				];
				if (!cancelled) {
					nextNonce = nonce;
					predicted = { launchId, ...suite };
				}
			} catch {
				if (!cancelled) {
					predicted = null;
				}
			} finally {
				if (!cancelled) predicting = false;
			}
		}, 280);

		return () => {
			cancelled = true;
			clearTimeout(timer);
		};
	});

	let initialBuyWei = $derived.by(() => {
		const trimmed = initialBuyEth.trim();
		if (!trimmed || trimmed === '0' || trimmed === '0.0') return 0n;
		try {
			return parseEther(trimmed);
		} catch {
			return -1n;
		}
	});

	interface ValidatedLaunch {
		readonly cleanName: string;
		readonly cleanSymbol: string;
		readonly effectivePayout: string;
		readonly walletAddress: Address;
	}

	/** Shared input validation for the review step and the confirm action. */
	function validateLaunchForm(): ValidatedLaunch | null {
		if (!manifest) {
			errorMsg = `TokenFactory is not deployed on ${activeChain.name} yet. Switch to a deployed network (${deployedChainsSummary}).`;
			return null;
		}
		if (!wallet.isConnected || !wallet.address) {
			errorMsg = 'Connect a browser wallet before launching a token suite.';
			return null;
		}
		const cleanName = name.trim();
		const cleanSymbol = symbol.trim();
		if (!cleanName || cleanName.length > 64) {
			errorMsg = 'Token name must be 1 to 64 characters.';
			return null;
		}
		if (!cleanSymbol || cleanSymbol.length > 32) {
			errorMsg = 'Token symbol must be 1 to 32 characters.';
			return null;
		}
		const effectivePayout = payoutAddress.trim() || wallet.address;
		if (!isAddress(effectivePayout)) {
			errorMsg = 'Creator payout address must be a valid EVM address.';
			return null;
		}
		if (initialBuyWei < 0n) {
			errorMsg = 'Enter a valid ETH amount for the optional first buy (or 0).';
			return null;
		}
		if (initialBuyWei > 0n && initialBuyWei < PROTOCOL_CONSTANTS.minTradeWei) {
			errorMsg = 'Optional first buy must be 0 or at least 0.0001 ETH (dust floor).';
			return null;
		}
		return { cleanName, cleanSymbol, effectivePayout, walletAddress: wallet.address };
	}

	function closeReview() {
		reviewOpen = false;
		reviewAcks = [false, false, false];
	}

	let reviewLines = $derived(
		buildLaunchReview({
			name,
			symbol,
			lockupDays,
			buyCreatorFeeBps,
			sellCreatorFeeBps,
			presetLabel: presetLabel(preset),
			venue,
			payoutAddress: payoutAddress.trim() || wallet.address || '',
			initialBuyEth,
			chainName: activeChain.name
		})
	);

	// Any form input change while the review is open closes it and resets the
	// acknowledgement checkboxes.
	$effect(() => {
		const signature = [
			name,
			symbol,
			String(preset),
			String(lockupDays),
			String(buyCreatorFeeBps),
			String(sellCreatorFeeBps),
			String(venue),
			payoutAddress,
			initialBuyEth
		].join('\n');
		if (!reviewOpen) {
			lastFormSignature = signature;
			return;
		}
		if (signature !== lastFormSignature) {
			closeReview();
		}
	});

	async function handleLaunch(event: Event) {
		event.preventDefault();
		if (LAUNCHES_PAUSED) {
			errorMsg = LAUNCH_PAUSE_BANNER;
			return;
		}
		errorMsg = null;
		txHash = null;
		deployedToken = null;

		const validated = validateLaunchForm();
		if (!validated) return;

		// First submit only opens the review panel; the transaction happens on confirm.
		reviewOpen = true;
		reviewAcks = [false, false, false];
	}

	async function confirmLaunch() {
		if (LAUNCHES_PAUSED) {
			errorMsg = LAUNCH_PAUSE_BANNER;
			return;
		}
		errorMsg = null;
		txHash = null;
		deployedToken = null;

		const validated = validateLaunchForm();
		if (!validated) return;
		const { cleanName, cleanSymbol, effectivePayout, walletAddress } = validated;

		if (wallet.chainId !== chainId) {
			await wallet.switchChain(chainId);
		}

		submitting = true;
		try {
			const publicClient = getPublicClient(chainId);
			const walletClient = wallet.getWalletClient(chainId);

			// Re-read deterministic prediction right before signing to guarantee exact token link.
			const nonce = (await publicClient.readContract({
				address: manifest.contracts.tokenFactory,
				abi: ABIS.tokenFactory,
				functionName: 'deployerNonce',
				args: [walletAddress]
			})) as bigint;
			const [, suite] = (await publicClient.readContract({
				address: manifest.contracts.tokenFactory,
				abi: ABIS.tokenFactory,
				functionName: 'predictSuite',
				args: [walletAddress, nonce, cleanName, cleanSymbol, venue]
			})) as [Hex, { token: Address }];

			const launchParams = {
				name: cleanName,
				symbol: cleanSymbol,
				lockupPeriod: BigInt(lockupDays) * 86_400n,
				buyCreatorFeeBps,
				sellCreatorFeeBps,
				preset,
				venue,
				creatorPayoutAddress: effectivePayout as Address
			};

			const estimatedGas = await publicClient.estimateContractGas({
				address: manifest.contracts.tokenFactory,
				abi: ABIS.tokenFactory,
				functionName: 'launchToken',
				args: [launchParams],
				value: initialBuyWei,
				account: walletAddress
			});
			// Keep buffered gas strictly below the EIP-7825 per-transaction cap (16,777,216)
			// so wallets like MetaMask do not pad ~14.9M atomic 7-contract deploys past the cap.
			const EIP7825_SAFE_CAP = 16_500_000n;
			const bufferedGas = estimatedGas + 1_000_000n;
			const gasLimit = bufferedGas > EIP7825_SAFE_CAP ? EIP7825_SAFE_CAP : bufferedGas;

			const { request } = await publicClient.simulateContract({
				address: manifest.contracts.tokenFactory,
				abi: ABIS.tokenFactory,
				functionName: 'launchToken',
				args: [launchParams],
				value: initialBuyWei,
				gas: gasLimit,
				account: walletAddress
			});

			const hash = await walletClient.writeContract(request);
			txHash = hash;
			await publicClient.waitForTransactionReceipt({ hash });
			deployedToken = suite.token;
			closeReview();
		} catch (err) {
			errorMsg = decodeProtocolError(err, 'Launch transaction reverted or rejected.');
		} finally {
			submitting = false;
		}
	}
</script>

<div class="mb-6 flex flex-wrap items-center justify-between gap-3">
	<div>
		<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-3xl">
			Launch a SafeSuperToken Suite
		</h1>
		<p class="mt-1 text-sm text-base-content/70">
			Deploys 7 immutable CREATE2 contracts atomically via zero-admin TokenFactory on {activeChain.name}.
		</p>
	</div>
	<a href="/" class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs">
		&larr; Back to Explorer
	</a>
</div>

<div
	class="mb-6 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-warning/35 bg-warning/8 px-4 py-3 text-xs leading-relaxed text-base-content/85"
	data-testid="launch-open-beta-notice"
>
	<p>
		<strong class="font-semibold text-base-content">v1 Open Beta (External Audit Pending):</strong>
		Frozen <span class="font-mono">v1.0.0-rc1</span> contracts are self-audited (Slither,
		<span class="font-mono">forge lint</span>, 5,000-run fuzz &amp; 512x100 stateful invariants clean),
		not yet signed off by a commercial third-party firm. Launches are rug-resistant by on-chain design,
		never risk-free.
	</p>
	<a href="/audit" class="font-mono font-semibold text-primary underline underline-offset-2">
		Open Security Review &rarr;
	</a>
</div>

{#if LAUNCHES_PAUSED}
	<!-- In-page pause notice for the launch wizard. Trading is never affected. -->
	<div
		class="mb-6 rounded-xl border border-info/35 bg-info/10 px-4 py-3 text-xs leading-relaxed text-base-content/85"
		role="status"
		data-testid="launch-page-pause-notice"
	>
		{LAUNCH_PAUSE_BANNER}
		<a href="/" class="ml-2 font-semibold text-primary hover:underline">Browse existing tokens &rarr;</a>
	</div>
{/if}

{#if !manifest}
	<div class="mb-6 rounded-xl border border-warning/40 bg-warning/10 p-4 text-sm text-warning">
		No v1 TokenFactory manifest is active for {activeChain.name} yet. Switch your
		network selector to <strong>{deployedChainsSummary}</strong> to deploy live.
	</div>
{/if}

<div class="grid gap-6 lg:grid-cols-12">
	<!-- Launch Form -->
	<form
		onsubmit={handleLaunch}
		class="space-y-6 rounded-xl border border-base-300 bg-base-200 p-5 sm:p-6 lg:col-span-7"
	>
		<!-- Metadata -->
		<div class="grid gap-4 sm:grid-cols-2">
			<label class="block">
				<span class="mb-1.5 block text-xs font-semibold text-base-content">Token Name</span>
				<input
					type="text"
					maxlength="64"
					required
					class="input input-bordered w-full bg-base-100 text-sm"
					bind:value={name}
					placeholder="e.g. Vault Guardian"
				/>
			</label>
			<label class="block">
				<span class="mb-1.5 block text-xs font-semibold text-base-content">Token Symbol</span>
				<input
					type="text"
					maxlength="32"
					required
					class="input input-bordered w-full bg-base-100 font-mono text-sm uppercase"
					bind:value={symbol}
					placeholder="e.g. VGRD"
				/>
			</label>
		</div>

		<!-- Bonding Curve Preset -->
		<div>
			<div class="mb-2 text-xs font-semibold text-base-content">Bonding Curve Preset</div>
			<div class="grid gap-2.5 sm:grid-cols-3">
				{#each CURVE_PRESETS as item (item.key)}
					<button
						type="button"
						class="rounded-xl border p-3.5 text-left transition {preset === item.preset
							? 'border-primary bg-primary/10'
							: 'border-base-300 bg-base-100 hover:border-base-content/30'}"
						onclick={() => (preset = item.preset)}
					>
						<div class="flex items-center justify-between">
							<span class="text-sm font-bold text-base-content">{item.label}</span>
							<span class="font-mono text-xs text-primary">{item.targetEth} ETH</span>
						</div>
						<div class="mt-1 text-[11px] text-base-content/65">{item.summary}</div>
					</button>
				{/each}
			</div>
		</div>

		<!-- Lockup Period Slider -->
		<div class="rounded-xl border border-base-300 bg-base-100 p-4">
			<div class="flex items-center justify-between text-xs">
				<span class="font-semibold text-base-content">Hard Lockup Period (Linear Ramp)</span>
				<span class="font-mono font-bold text-primary">{lockupDays} days</span>
			</div>
			<input
				type="range"
				min={PROTOCOL_CONSTANTS.minLockupDays}
				max={PROTOCOL_CONSTANTS.maxLockupDays}
				step="1"
				class="range range-primary range-xs mt-3 w-full"
				bind:value={lockupDays}
			/>
			<div class="mt-1 flex justify-between font-mono text-[11px] text-base-content/55">
				<span>3 days min</span>
				<span>7 days default</span>
				<span>14 days max</span>
			</div>
		</div>

		<!-- Creator Fee Sliders -->
		<div class="grid gap-4 sm:grid-cols-2">
			<div class="rounded-xl border border-base-300 bg-base-100 p-4">
				<div class="flex items-center justify-between text-xs">
					<span class="font-semibold text-base-content">Buy Creator Fee</span>
					<span class="font-mono text-primary">{(buyCreatorFeeBps / 100).toFixed(2)}%</span>
				</div>
				<input
					type="range"
					min="0"
					max={PROTOCOL_CONSTANTS.maxCreatorFeeBps}
					step="10"
					class="range range-accent range-xs mt-3 w-full"
					bind:value={buyCreatorFeeBps}
				/>
				<div class="mt-1 flex justify-between font-mono text-[10px] text-base-content/55">
					<span>0.00%</span>
					<span>1.00% default</span>
					<span>2.00% cap</span>
				</div>
			</div>

			<div class="rounded-xl border border-base-300 bg-base-100 p-4">
				<div class="flex items-center justify-between text-xs">
					<span class="font-semibold text-base-content">Sell Creator Fee</span>
					<span class="font-mono text-primary">{(sellCreatorFeeBps / 100).toFixed(2)}%</span>
				</div>
				<input
					type="range"
					min="0"
					max={PROTOCOL_CONSTANTS.maxCreatorFeeBps}
					step="10"
					class="range range-accent range-xs mt-3 w-full"
					bind:value={sellCreatorFeeBps}
				/>
				<div class="mt-1 flex justify-between font-mono text-[10px] text-base-content/55">
					<span>0.00%</span>
					<span>1.00% default</span>
					<span>2.00% cap</span>
				</div>
			</div>
		</div>

		<!-- Graduation DEX Venue -->
		<div>
			<div class="mb-2 text-xs font-semibold text-base-content">Graduation DEX Venue</div>
			<div class="grid gap-2.5 sm:grid-cols-2">
				<button
					type="button"
					class="rounded-xl border p-3.5 text-left transition {venue === 0
						? 'border-primary bg-primary/10'
						: 'border-base-300 bg-base-100'}"
					onclick={() => (venue = 0)}
				>
					<div class="flex items-center justify-between">
						<span class="text-sm font-bold text-base-content">Uniswap V4</span>
						<span class="badge badge-primary badge-xs font-mono">PRIMARY</span>
					</div>
					<p class="mt-1 text-[11px] text-base-content/65">
						Sealed full-range NFT position paired with SafeSuperHook (0x30CC).
					</p>
				</button>

				<button
					type="button"
					disabled={!v2Supported}
					class="rounded-xl border p-3.5 text-left transition {!v2Supported
						? 'cursor-not-allowed border-base-300/60 bg-base-100/40 opacity-55'
						: venue === 1
							? 'border-primary bg-primary/10'
							: 'border-base-300 bg-base-100'}"
					onclick={() => (venue = 1)}
				>
					<div class="flex items-center justify-between">
						<span class="text-sm font-bold text-base-content">Uniswap V2</span>
						<span class="badge badge-ghost badge-xs font-mono">
							{v2Supported ? 'FALLBACK' : 'DISABLED ON CHAIN'}
						</span>
					</div>
					<p class="mt-1 text-[11px] text-base-content/65">
						{v2Supported
							? 'LP tokens permanently burned to 0x...dEaD at graduation.'
							: `Uniswap V2 factory is not configured in ChainConfigLib on ${activeChain.name}.`}
					</p>
				</button>
			</div>
		</div>

		<!-- Creator Payout & Optional Initial Buy -->
		<div class="grid gap-4 sm:grid-cols-2">
			<label class="block">
				<span class="mb-1.5 block text-xs font-semibold text-base-content">
					Creator Payout Address
				</span>
				<input
					type="text"
					required
					class="input input-bordered w-full bg-base-100 font-mono text-xs"
					bind:value={payoutAddress}
					placeholder="0x... ETH fee recipient"
				/>
			</label>

			<label class="block" title="Your own first buy, made in the same transaction as the launch, so no bot can buy before you. It is a normal curve buy with normal fees, capped at 0.25% of supply.">
				<span class="mb-1.5 block text-xs font-semibold text-base-content">
					Optional first buy (ETH)
				</span>
				<input
					type="text"
					inputmode="decimal"
					class="input input-bordered w-full bg-base-100 font-mono text-sm"
					bind:value={initialBuyEth}
					placeholder="0"
				/>
				<span class="mt-1 block text-[11px] text-base-content/55">
					0 to launch only, or &ge; 0.0001 ETH (capped by 0.25% opening tx limit).
				</span>
				<span class="mt-1 block text-[11px] text-base-content/55">
					Your own first buy, made in the same transaction as the launch, so no bot can buy before you. It is a normal curve buy with normal fees, capped at 0.25% of supply. Fixed at 1B per chain, separate markets, no bridge in v1.
				</span>
			</label>
		</div>

		{#if errorMsg}
			<div class="rounded-lg border border-error/40 bg-error/10 p-3 text-xs text-error">
				{errorMsg}
			</div>
		{/if}

		{#if deployedToken && txHash}
			<div class="space-y-2 rounded-xl border border-primary/45 bg-primary/10 p-4 text-xs">
				<div class="font-semibold text-primary">
					7-Contract SafeSuperToken Suite Deployed Successfully!
				</div>
				<div class="font-mono text-base-content/85 break-all">
					Token: {deployedToken}
				</div>
				<div class="flex flex-wrap gap-2 pt-1">
					<a href={`/token/${chainId}/${deployedToken}`} class="btn btn-primary btn-xs">
						Open Safety Verification Dashboard &rarr;
					</a>
					{#if launchTxUrl}
						<a href={launchTxUrl} target="_blank" rel="noreferrer" class="btn btn-ghost btn-xs font-mono">
							View Tx on {explorerName}
						</a>
					{/if}
				</div>
			</div>
		{/if}

		{#if reviewOpen}
			<LaunchReviewPanel
				lines={reviewLines}
				{lockupDays}
				{chainId}
				bind:acks={reviewAcks}
				{submitting}
				onConfirm={() => void confirmLaunch()}
				onBack={closeReview}
			/>
		{:else}
			<button
				type="submit"
				class="btn btn-primary w-full font-semibold"
				disabled={LAUNCHES_PAUSED || submitting || !manifest}
				title={LAUNCHES_PAUSED ? LAUNCH_PAUSE_BUTTON_TITLE : undefined}
				data-testid="launch-submit-btn"
			>
				{#if LAUNCHES_PAUSED}
					New Launches Paused for v1.1
				{:else if submitting}
					Simulating & Deploying 7-Contract Suite...
				{:else if !wallet.isConnected}
					Connect Wallet to Launch
				{:else}
					Launch Rug-Resistant Suite on {activeChain.name}
				{/if}
			</button>

			<p class="text-[11px] leading-relaxed text-base-content/60">
				MetaMask tip: atomic 7-contract deployment uses ~15.3M gas. If MetaMask defaults Network
				Fee to <span class="font-medium text-base-content/80">Paid by MetaMask</span> (smart account
				activation), switch Network Fee to standard <span class="font-mono text-base-content/80">ETH</span>
				gas before confirming.
			</p>
		{/if}
	</form>

	<!-- Right Column: Live Deterministic CREATE2 Suite Preview -->
	<aside class="space-y-5 lg:col-span-5">
		<section class="rounded-xl border border-base-300 bg-base-200 p-5">
			<div class="flex items-center justify-between gap-2">
				<div>
					<h2 class="text-base font-semibold text-base-content">Deterministic CREATE2 Preview</h2>
					<p class="text-xs text-base-content/65">
						Computed live via <span class="font-mono">TokenFactory.predictSuite()</span>.
					</p>
				</div>
				{#if predicting}
					<span class="loading loading-spinner loading-xs text-primary"></span>
				{:else}
					<span class="badge badge-outline border-primary/40 font-mono text-[11px] text-primary">
						NONCE #{nextNonce.toString()}
					</span>
				{/if}
			</div>

			{#if predicted}
				<div class="mt-4 space-y-2 font-mono text-xs">
					<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
						<div class="text-[10px] uppercase text-base-content/55">Launch ID</div>
						<div class="mt-0.5 break-all text-[11px] text-primary">{predicted.launchId}</div>
					</div>
					{#each [
						['SafeSuperToken', predicted.token],
						['BondingCurve', predicted.curve],
						['LP Adapter', predicted.lpAdapter],
						['FeeDisbursement (FDC)', predicted.feeDisbursement],
						['AutonomousTreasury (T1)', predicted.treasury],
						['BoostVault', predicted.boostVault],
						['CTOGovernor', predicted.governor]
					] as [label, addr] (label)}
						<div class="flex items-center justify-between rounded-lg border border-base-300/80 bg-base-100 px-3 py-2">
							<span class="text-base-content/65">{label}</span>
							<span class="text-base-content">{shortenAddress(addr, 8, 6)}</span>
						</div>
					{/each}
				</div>
			{:else}
				<div class="mt-4 rounded-lg border border-dashed border-base-300 bg-base-100/60 p-4 text-xs text-base-content/65">
					Enter a Token Name and Symbol to preview all 7 deterministic CREATE2 addresses before
					signing. Identical deployer, nonce, name, and symbol yield identical addresses across
					admitted EVM chains. 1B per chain, separate markets, no bridge in v1.
				</div>
			{/if}
		</section>

		<section class="space-y-3 text-xs">
			<!-- Same TLDR source as every other page, so launchers see the exact rules. -->
			<TldrPanel lockupDays={lockupDays} chainId={chainId} />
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
		</section>
	</aside>
</div>
