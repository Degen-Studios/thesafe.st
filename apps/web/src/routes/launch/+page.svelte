<!-- apps/web/src/routes/launch/+page.svelte -->
<script lang="ts">
	import { isAddress, parseEther, zeroAddress, type Address, type Hex } from 'viem';

	import { ABIS, DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import { uploadTokenMetadata } from '#lib/api.ts';
	import {
		explorerTxUrl,
		getChainById,
		getPublicClient,
		presetLabel,
		PROTOCOL_CONSTANTS,
		V1_1_CURVE_PRESETS
	} from '#lib/protocol/chains.ts';
	import { buildLaunchReview } from '#lib/protocol/disclosures.ts';
	import {
		bytesToBase64,
		sha256Hex,
		tokenMetadataSigningMessage,
		validateOptionalHttpsUrl
	} from '#lib/protocol/tokenMetadata.ts';
	import LaunchCustomizeDrawer from '#lib/components/LaunchCustomizeDrawer.svelte';
	import LaunchMetadataCard from '#lib/components/LaunchMetadataCard.svelte';
	import LaunchPreviewPanel from '#lib/components/LaunchPreviewPanel.svelte';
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

	// Optional logo plus website/social links, published after the launch confirms.
	let logoFile = $state<{ name: string; bytes: Uint8Array } | null>(null);
	let logoPreviewUrl = $state<string | null>(null);
	let logoError = $state<string | null>(null);
	let socialsOpen = $state(false);
	let socials = $state({
		website: '',
		xUrl: '',
		telegramUrl: '',
		discordUrl: '',
		farcasterUrl: '',
		githubUrl: ''
	});
	let description = $state('');
	let metadataStatus = $state<'idle' | 'publishing' | 'published' | 'failed'>('idle');
	let metadataError = $state<string | null>(null);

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
	let activePreset = $derived(V1_1_CURVE_PRESETS[preset] ?? V1_1_CURVE_PRESETS[1]);

	const SOCIAL_FIELDS = [
		{ key: 'website', label: 'Website', placeholder: 'https://yoursite.com' },
		{ key: 'xUrl', label: 'X', placeholder: 'https://x.com/yourhandle' },
		{ key: 'telegramUrl', label: 'Telegram', placeholder: 'https://t.me/yourgroup' },
		{ key: 'discordUrl', label: 'Discord', placeholder: 'https://discord.gg/yourinvite' },
		{ key: 'farcasterUrl', label: 'Farcaster', placeholder: 'https://warpcast.com/yourhandle' },
		{ key: 'githubUrl', label: 'GitHub', placeholder: 'https://github.com/you/repo' }
	] as const;

	let hasExtras = $derived(
		Boolean(logoFile) ||
			SOCIAL_FIELDS.some((field) => socials[field.key].trim() !== '') ||
			description.trim() !== ''
	);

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
			errorMsg = 'Connect a browser wallet before launching a token.';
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
		for (const field of SOCIAL_FIELDS) {
			const urlError = validateOptionalHttpsUrl(field.label, socials[field.key]);
			if (urlError) {
				errorMsg = urlError;
				return null;
			}
		}
		if (description.trim().length > 500) {
			errorMsg = 'Description must be 500 characters or fewer.';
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

	/** Signs and publishes the optional logo and links after a successful launch. */
	async function publishMetadata(token: string) {
		if (!wallet.address) return;
		metadataStatus = 'publishing';
		metadataError = null;
		try {
			// Empty string (not the hash of empty bytes) when no logo was picked, so
			// socials-only uploads match the API's signing payload.
			const logoSha256 = logoFile ? await sha256Hex(logoFile.bytes) : '';
			const message = tokenMetadataSigningMessage({
				chainId,
				token,
				logoSha256,
				website: socials.website.trim(),
				xUrl: socials.xUrl.trim(),
				telegramUrl: socials.telegramUrl.trim(),
				discordUrl: socials.discordUrl.trim(),
				farcasterUrl: socials.farcasterUrl.trim(),
				githubUrl: socials.githubUrl.trim(),
				description: description.trim()
			});
			const signature = (await wallet.getWalletClient(chainId).signMessage({
				account: wallet.address,
				message
			})) as Hex;
			await uploadTokenMetadata(chainId, token, {
				author: wallet.address,
				signature,
				logoBase64: logoFile ? bytesToBase64(logoFile.bytes) : null,
				website: socials.website.trim(),
				xUrl: socials.xUrl.trim(),
				telegramUrl: socials.telegramUrl.trim(),
				discordUrl: socials.discordUrl.trim(),
				farcasterUrl: socials.farcasterUrl.trim(),
				githubUrl: socials.githubUrl.trim(),
				description: description.trim()
			});
			metadataStatus = 'published';
		} catch (err) {
			metadataStatus = 'failed';
			metadataError = decodeProtocolError(err, 'Could not publish your logo & links.');
		}
	}

	async function confirmLaunch() {
		if (LAUNCHES_PAUSED) {
			errorMsg = LAUNCH_PAUSE_BANNER;
			return;
		}
		errorMsg = null;
		txHash = null;
		deployedToken = null;
		metadataStatus = 'idle';
		metadataError = null;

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
			if (hasExtras) void publishMetadata(suite.token);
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
			Launch a token in one screen
		</h1>
		<p class="mt-1 text-sm text-base-content/70">
			Fixed 1B supply on {activeChain.name}, built-in rug-resistance protections, and no curve
			skip. Every launch follows the same permanent rules.
		</p>
	</div>
	<a href="/" class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs">
		&larr; Back to Explorer
	</a>
</div>

<div
	class="mb-6 rounded-xl border border-warning/35 bg-warning/8 px-4 py-3 text-xs leading-relaxed text-base-content/85"
	data-testid="launch-open-beta-notice"
>
	<p>
		<strong class="font-semibold text-base-content">v1 Open Beta:</strong>
		contracts are self-audited, commercial audit pending. Launches are rug-resistant by on-chain
		design, never risk-free.
		<a href="/audit" class="font-mono font-semibold text-primary underline underline-offset-2">
			Open Security Review &rarr;
		</a>
	</p>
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
		class="space-y-5 rounded-xl border border-base-300 bg-base-200 p-5 sm:p-6 lg:col-span-7"
	>
		<!-- Name and symbol: the only required inputs -->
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
				<span class="mb-1.5 block text-xs font-semibold text-base-content">Ticker Symbol</span>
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

		<!-- Optional logo plus website/social links, published after launch confirms -->
		<LaunchMetadataCard
			bind:logoFile
			bind:logoPreviewUrl
			bind:logoError
			bind:socialsOpen
			bind:socials
			bind:description
		/>

		<!-- Plain-English summary of what is always included -->
		<div class="rounded-xl border border-base-300 bg-base-100 p-4">
			<div class="text-xs font-semibold text-base-content">Safe defaults (included automatically)</div>
			<ul class="mt-2 space-y-1 text-xs leading-relaxed text-base-content/75">
				<li>
					Funding goal: {activePreset.label} ({activePreset.targetEth} ETH, 50% of supply on curve)
				</li>
				<li>Lockup: {lockupDays}-day base lockup (stretches up to 14 days during fast buying)</li>
				<li>
					Creator fees: {(buyCreatorFeeBps / 100).toFixed(2)}% buy /
					{(sellCreatorFeeBps / 100).toFixed(2)}% sell in ETH
				</li>
				<li>
					Liquidity: permanent sealed {venue === 0 ? 'Uniswap V4' : 'Uniswap V2'} pool
					(25% of supply)
				</li>
				<li>
					Opening caps: 0.50% per wallet, 0.25% per buy, one buy per block until 25% of the curve
					is sold
				</li>
				<li>Supply: 1B per chain, separate markets, no bridge in v1</li>
			</ul>
		</div>

		<LaunchCustomizeDrawer
			bind:preset
			bind:lockupDays
			bind:buyCreatorFeeBps
			bind:sellCreatorFeeBps
			bind:venue
			bind:payoutAddress
			bind:initialBuyEth
			{v2Supported}
			chainName={activeChain.name}
		/>

		{#if errorMsg}
			<div class="rounded-lg border border-error/40 bg-error/10 p-3 text-xs text-error">
				{errorMsg}
			</div>
		{/if}

		{#if deployedToken && txHash}
			<div
				class="space-y-2 rounded-xl border border-primary/45 bg-primary/10 p-4 text-xs"
				data-testid="launch-success"
			>
				<div class="font-semibold text-primary">Your token is live on {activeChain.name}!</div>
				<div class="font-mono text-base-content/85 break-all">Token: {deployedToken}</div>
				<div class="flex flex-wrap gap-2 pt-1">
					<a href={`/token/${chainId}/${deployedToken}`} class="btn btn-primary btn-xs">
						Open your token page &rarr;
					</a>
					{#if launchTxUrl}
						<a href={launchTxUrl} target="_blank" rel="noreferrer" class="btn btn-ghost btn-xs font-mono">
							View Tx on {explorerName}
						</a>
					{/if}
				</div>
				{#if hasExtras}
					<div class="border-t border-primary/30 pt-2">
						{#if metadataStatus === 'publishing'}
							<span class="badge badge-ghost badge-sm gap-1.5">
								<span class="loading loading-spinner loading-xs"></span>
								Publishing logo & links...
							</span>
						{:else if metadataStatus === 'published'}
							<span class="badge badge-success badge-sm">Logo &amp; links published</span>
						{:else}
							<p class="text-warning">
								{metadataError ?? 'Your logo & links were not published.'}
							</p>
							<div class="mt-1.5 flex flex-wrap items-center gap-2">
								{#if deployedToken}
									<button
										type="button"
										class="btn btn-warning btn-xs"
										onclick={() => deployedToken && void publishMetadata(deployedToken)}
									>
										Retry publishing logo & links
									</button>
									<a
										href={`/token/${chainId}/${deployedToken}/submit`}
										class="text-primary underline underline-offset-2"
									>
										Publish later from your token page
									</a>
								{/if}
							</div>
						{/if}
					</div>
				{/if}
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
					Deploying your token...
				{:else if !wallet.isConnected}
					Connect Wallet to Launch
				{:else}
					Launch your token on {activeChain.name}
				{/if}
			</button>
		{/if}
	</form>

	<!-- Right Column: rules and advanced preview -->
	<aside class="space-y-5 lg:col-span-5">
		<TldrPanel {lockupDays} {chainId} />

		<LaunchPreviewPanel {chainId} {manifest} {predicted} {predicting} {nextNonce} />
	</aside>
</div>