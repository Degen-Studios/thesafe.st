<!-- apps/web/src/lib/components/HolderVaultPanel.svelte -->
<script lang="ts">
	import { browser } from '$app/env';
	import { onDestroy } from 'svelte';
	import {
		encodeAbiParameters,
		keccak256,
		toHex,
		type Address,
		type Hex
	} from 'viem';

	import type { BoostCohortView, LaunchRow, WalletPositionResponse } from '#lib/api.ts';
	import { ABIS } from '#lib/protocol/abis.ts';
	import {
		explorerTxUrl,
		formatToken,
		getPublicClient,
		parseBigIntSafe,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let {
		chainId,
		launch,
		position = null,
		loading = false,
		onRefresh
	}: {
		chainId: number;
		launch: LaunchRow;
		position?: WalletPositionResponse | null;
		loading?: boolean;
		onRefresh?: () => void;
	} = $props();

	interface StoredCommit {
		epochId: number;
		salt: Hex;
		commitHash: Hex;
		committedAt: number;
	}

	let selectedEpochId = $state(0);
	let saltHex = $state<Hex>(generateSalt());
	let manualSaltInput = $state('');
	let storedCommits = $state<Record<number, StoredCommit>>({});
	let busy = $state(false);
	let errorMsg = $state<string | null>(null);
	let txHash = $state<Hex | null>(null);
	let nowSec = $state(Math.floor(Date.now() / 1000));

	// Secret masking state: salts and commit hash previews stay hidden until
	// the user explicitly reveals them, so shoulder-surfing never exposes them.
	const MASKED_SECRET = '••••••••••••••••••••••••••••••••';
	let showSalt = $state(false);
	let showCommitHash = $state(false);
	let showSavedSalt = $state(false);
	let showManualSalt = $state(false);
	let copiedField = $state<'salt' | 'saved' | null>(null);
	let copyTimer: ReturnType<typeof setTimeout> | null = null;

	$effect(() => {
		const timer = setInterval(() => {
			nowSec = Math.floor(Date.now() / 1000);
		}, 1000);
		return () => clearInterval(timer);
	});

	function clearCopiedState() {
		if (copyTimer !== null) {
			clearTimeout(copyTimer);
			copyTimer = null;
		}
		copiedField = null;
	}

	// Re-mask everything whenever the wallet, chain, launch, or epoch changes.
	$effect(() => {
		// Reading these values registers the effect's reactivity dependencies.
		const scope = `${selectedEpochId}|${wallet.address ?? ''}|${chainId}|${launch.token}`;
		void scope;
		showSalt = false;
		showCommitHash = false;
		showSavedSalt = false;
		showManualSalt = false;
		clearCopiedState();
	});

	onDestroy(() => {
		clearCopiedState();
	});

	async function copySecret(value: string, field: 'salt' | 'saved') {
		if (typeof navigator === 'undefined' || !navigator.clipboard?.writeText) return;
		try {
			await navigator.clipboard.writeText(value);
			if (copyTimer !== null) clearTimeout(copyTimer);
			copiedField = field;
			copyTimer = setTimeout(() => {
				copiedField = null;
				copyTimer = null;
			}, 1500);
		} catch {
			// Clipboard API unavailable or denied; never claim a failed copy succeeded.
		}
	}

	function generateSalt(): Hex {
		const bytes = new Uint8Array(32);
		if (typeof crypto !== 'undefined' && crypto.getRandomValues) {
			crypto.getRandomValues(bytes);
		} else {
			for (let i = 0; i < bytes.length; i += 1) {
				bytes[i] = Math.floor(Math.random() * 256);
			}
		}
		return toHex(bytes);
	}

	function handleRegenerateSalt() {
		saltHex = generateSalt();
		showSalt = false;
		showCommitHash = false;
		if (copiedField === 'salt') {
			clearCopiedState();
		}
	}

	let storageKey = $derived(
		wallet.address
			? `safest_boost_${chainId}_${launch.token.toLowerCase()}_${wallet.address.toLowerCase()}`
			: null
	);

	$effect(() => {
		if (!browser || !storageKey) {
			storedCommits = {};
			return;
		}
		try {
			const raw = window.localStorage.getItem(storageKey);
			storedCommits = raw ? (JSON.parse(raw) as Record<number, StoredCommit>) : {};
		} catch {
			storedCommits = {};
		}
	});

	function persistCommit(entry: StoredCommit | null, epochId: number) {
		const next = { ...storedCommits };
		if (entry) {
			next[epochId] = entry;
		} else {
			delete next[epochId];
		}
		storedCommits = next;
		if (browser && storageKey) {
			try {
				window.localStorage.setItem(storageKey, JSON.stringify(next));
			} catch {
				// Local storage unavailable; keep in-memory state.
			}
		}
	}

	let unlockedPct = $derived(
		position ? Math.min(100, position.unlockedPercentBps / 100) : 0
	);
	let lockupDays = $derived(
		Math.round(Number(position?.lockupPeriodSeconds ?? launch.lockup_period) / 86_400)
	);
	let tenureDays = $derived(
		position ? Math.floor(Number(position.tenureSeconds) / 86_400) : 0
	);
	let rampDiscountPct = $derived(
		position ? position.rampDiscountBps / 100 : 0
	);
	// Max continuous TWAB sell-ramp discount reaches 100% over 365 days.
	let tenureProgressPct = $derived(Math.min(100, (tenureDays / 365) * 100));

	let cohorts = $derived<BoostCohortView[]>(position?.cohorts ?? []);
	let cohortCards = $derived(
		cohorts.map((cohort) => ({ cohort, state: cohortWindowStatus(cohort) }))
	);
	let txExplorerUrl = $derived(txHash ? explorerTxUrl(chainId, txHash) : null);
	// Prefer the chain-reported timestamp so cohort badges stay accurate on
	// time-warped Anvil forks; fall back to wall clock when absent or invalid.
	let effectiveNowSec = $derived.by(() => {
		const chainTs = Number(position?.chainTimestamp);
		return Number.isFinite(chainTs) && chainTs > 0 ? chainTs : nowSec;
	});
	let activeCohort = $derived(
		cohorts.find((c) => c.epochId === selectedEpochId) ?? null
	);
	let savedCommit = $derived(storedCommits[selectedEpochId] ?? null);

	// Matches BoostVault.sol line 202: keccak256(abi.encode(msg.sender, epochId, salt))
	let commitHashPreview = $derived.by((): Hex | null => {
		if (!wallet.address || !saltHex) return null;
		try {
			return keccak256(
				encodeAbiParameters(
					[{ type: 'address' }, { type: 'uint256' }, { type: 'bytes32' }],
					[wallet.address, BigInt(selectedEpochId), saltHex]
				)
			);
		} catch {
			return null;
		}
	});

	function cohortWindowStatus(cohort: BoostCohortView): {
		label: string;
		canCommit: boolean;
		canReveal: boolean;
		badgeClass: string;
	} {
		const start = Number(cohort.windowStart);
		const end = Number(cohort.windowEnd);
		const now = effectiveNowSec;
		const commitCutoff = start + 42 * 3600;
		if (cohort.claimed) {
			return { label: 'Claimed', canCommit: false, canReveal: false, badgeClass: 'badge-primary' };
		}
		if (cohort.forfeited) {
			return { label: 'Expired (Sent to Treasury)', canCommit: false, canReveal: false, badgeClass: 'badge-error' };
		}
		if (now < start) {
			return { label: 'Waiting (365d)', canCommit: false, canReveal: false, badgeClass: 'badge-ghost' };
		}
		if (now >= end) {
			return { label: 'Window Expired', canCommit: false, canReveal: false, badgeClass: 'badge-neutral' };
		}
		if (cohort.committed) {
			return { label: 'Ready to Claim', canCommit: false, canReveal: true, badgeClass: 'badge-primary' };
		}
		if (now < commitCutoff) {
			return { label: 'Commit Open (0-42h)', canCommit: true, canReveal: false, badgeClass: 'badge-accent' };
		}
		return { label: 'Step 1 Closed (42-48h)', canCommit: false, canReveal: false, badgeClass: 'badge-warning' };
	}

	function formatEpochDate(unixSecStr: string): string {
		const sec = Number(unixSecStr);
		if (!Number.isFinite(sec) || sec <= 0) return 'TBD';
		return new Date(sec * 1000).toLocaleDateString(undefined, {
			year: 'numeric',
			month: 'short',
			day: 'numeric'
		});
	}

	async function handleCommit() {
		errorMsg = null;
		txHash = null;
		if (!wallet.isConnected || !wallet.address) {
			errorMsg = 'Connect a browser wallet to lock in your 1-year holder bonus.';
			return;
		}
		if (!commitHashPreview) {
			errorMsg = 'Could not generate a claim proof from your connected wallet.';
			return;
		}
		if (wallet.chainId !== chainId) {
			await wallet.switchChain(chainId);
		}

		busy = true;
		try {
			const publicClient = getPublicClient(chainId);
			const walletClient = wallet.getWalletClient(chainId);
			const { request } = await publicClient.simulateContract({
				address: launch.boost_vault as Address,
				abi: ABIS.boostVault,
				functionName: 'commitHolderBoost',
				args: [BigInt(selectedEpochId), commitHashPreview],
				account: wallet.address
			});
			const hash = await walletClient.writeContract(request);
			txHash = hash;
			await publicClient.waitForTransactionReceipt({ hash });

			persistCommit(
				{
					epochId: selectedEpochId,
					salt: saltHex,
					commitHash: commitHashPreview,
					committedAt: Date.now()
				},
				selectedEpochId
			);
			saltHex = generateSalt();
			showSalt = false;
			showCommitHash = false;
			showSavedSalt = false;
			clearCopiedState();
			onRefresh?.();
		} catch (err) {
			errorMsg = decodeProtocolError(err, 'Commit transaction failed.');
		} finally {
			busy = false;
		}
	}

	async function handleReveal() {
		errorMsg = null;
		txHash = null;
		if (!wallet.isConnected || !wallet.address) {
			errorMsg = 'Connect a browser wallet to claim your 1-year holder bonus.';
			return;
		}
		const revealSalt = (savedCommit?.salt ?? manualSaltInput.trim()) as Hex;
		if (!revealSalt || !revealSalt.startsWith('0x') || revealSalt.length !== 66) {
			errorMsg = 'Enter the exact secret code (0x followed by 64 hex characters) saved during Step 1.';
			return;
		}
		if (wallet.chainId !== chainId) {
			await wallet.switchChain(chainId);
		}

		busy = true;
		try {
			const publicClient = getPublicClient(chainId);
			const walletClient = wallet.getWalletClient(chainId);
			const { request } = await publicClient.simulateContract({
				address: launch.boost_vault as Address,
				abi: ABIS.boostVault,
				functionName: 'revealHolderBoost',
				args: [BigInt(selectedEpochId), revealSalt],
				account: wallet.address
			});
			const hash = await walletClient.writeContract(request);
			txHash = hash;
			await publicClient.waitForTransactionReceipt({ hash });

			persistCommit(null, selectedEpochId);
			manualSaltInput = '';
			showSavedSalt = false;
			showManualSalt = false;
			clearCopiedState();
			onRefresh?.();
		} catch (err) {
			errorMsg = decodeProtocolError(err, 'Reveal transaction failed.');
		} finally {
			busy = false;
		}
	}
</script>

<section
	class="rounded-xl border border-base-300 bg-base-200 p-5 sm:p-6"
	data-testid="holder-vault-panel"
>
	<div class="flex flex-wrap items-center justify-between gap-2">
		<div>
			<h2 class="text-base font-semibold text-base-content">Your Holdings & 1-Year Holder Bonus</h2>
			<p class="text-xs text-base-content/65">
				See how much you can sell now, how long you have held, and your 1-year ETH rewards.
			</p>
		</div>
		{#if wallet.isConnected}
			<span class="badge badge-outline border-primary/40 font-mono text-xs text-primary">
				{shortenAddress(wallet.address)}
			</span>
		{/if}
	</div>

	{#if !wallet.isConnected}
		<div class="mt-4 rounded-lg border border-base-300 bg-base-100 p-4 text-center">
			<p class="text-xs text-base-content/75">
				Connect your wallet to see your unlocked balance, unlock progress, holding streak, and
				1-year ETH rewards.
			</p>
			<button class="btn btn-primary btn-sm mt-3" onclick={() => wallet.connect()}>
				Connect Wallet
			</button>
		</div>
	{:else if loading && !position}
		<div class="mt-4 flex items-center gap-2 rounded-lg border border-base-300 bg-base-100 p-4 text-xs text-base-content/70">
			<span class="loading loading-spinner loading-xs text-primary"></span>
			<span>Reading your live balance and reward status from the blockchain...</span>
		</div>
	{:else}
		<!-- Balances -->
		<div class="mt-4 grid grid-cols-1 gap-3 sm:grid-cols-3">
			<div class="rounded-lg border border-base-300 bg-base-100 p-3">
				<div class="text-[11px] uppercase tracking-wider text-base-content/60">Fully Unlocked</div>
				<div class="mt-1 font-mono text-base font-bold text-base-content">
					{formatToken(position?.freeBalance ?? '0')}
				</div>
				<div class="text-[11px] text-base-content/55">No lockup left</div>
			</div>

			<div class="rounded-lg border border-primary/35 bg-base-100 p-3">
				<div class="text-[11px] uppercase tracking-wider text-base-content/60">Ready to Sell Now</div>
				<div class="mt-1 font-mono text-base font-bold text-primary">
					{formatToken(position?.sellableBalance ?? '0')}
				</div>
				<div class="text-[11px] text-base-content/55">Available to sell right now</div>
			</div>

			<div class="rounded-lg border border-base-300 bg-base-100 p-3">
				<div class="text-[11px] uppercase tracking-wider text-base-content/60">Still Locked</div>
				<div class="mt-1 font-mono text-base font-bold text-warning">
					{formatToken(position?.lockedBalance ?? '0')}
				</div>
				<div class="text-[11px] text-base-content/55">
					{position?.activeBucketCount ?? '0'} / 32 daily lots
				</div>
			</div>
		</div>

		<!-- Linear unlock ramp -->
		<div class="mt-5">
			<div class="mb-1.5 flex items-center justify-between text-xs">
				<span class="font-medium text-base-content/85">
					Unlock Progress ({lockupDays}d Lockup)
				</span>
				<span class="font-mono text-primary">{unlockedPct.toFixed(1)}% ready to sell</span>
			</div>
			<progress
				class="progress h-2 w-full {unlockedPct >= 100 ? 'progress-primary' : 'progress-warning'}"
				value={unlockedPct}
				max="100"
			></progress>
		</div>

		<!-- TWAB Tenure & CTO Age -->
		<div class="mt-4">
			<div class="mb-1.5 flex flex-wrap items-center justify-between gap-2 text-xs">
				<span class="font-medium text-base-content/85">Holding Streak & Takeover Voting</span>
				<div class="flex items-center gap-2 font-mono">
					<span class="text-primary">{rampDiscountPct.toFixed(2)}% faster unlock</span>
					<span class="badge badge-xs {position?.ctoMinAgeMet ? 'badge-primary' : 'badge-ghost'}">
						{position?.ctoMinAgeMet ? 'Can Vote in Takeovers (14d+)' : `${tenureDays}d / 14d to vote`}
					</span>
				</div>
			</div>
			<progress class="progress progress-primary h-2 w-full" value={tenureProgressPct} max="100"></progress>
			<div class="mt-1 flex justify-between font-mono text-[11px] text-base-content/60">
				<span>Holding streak: {tenureDays}d</span>
				<span>14-day average balance: {formatToken(position?.twab14d ?? '0')} {launch.symbol}</span>
			</div>
		</div>

		<!-- Birthday Boost Commit-Reveal Widget -->
		<div class="mt-5 rounded-lg border border-base-300 bg-base-100 p-4">
			<div class="flex flex-wrap items-center justify-between gap-2">
				<div class="flex items-center gap-2">
					<span class="badge badge-accent badge-outline font-mono text-xs">BIRTHDAY BOOST</span>
					<h3 class="text-xs font-semibold text-base-content">
						1-Year Holder Bonus (2-Step Claim, 48h Window)
					</h3>
				</div>
				<div class="flex items-center gap-1.5 text-xs">
					<label for="boost-epoch-select" class="text-base-content/65">Epoch</label>
					<input
						id="boost-epoch-select"
						type="number"
						min="0"
						max="12"
						class="input input-xs input-bordered w-16 bg-base-200 font-mono"
						bind:value={selectedEpochId}
					/>
				</div>
			</div>

			{#if cohortCards.length > 0}
				<div class="mt-3 grid gap-2 sm:grid-cols-2">
					{#each cohortCards as entry (entry.cohort.epochId)}
						<button
							type="button"
							class="flex flex-col rounded-lg border p-2.5 text-left transition {selectedEpochId ===
							entry.cohort.epochId
								? 'border-primary bg-primary/10'
								: 'border-base-300 bg-base-200/60 hover:border-base-content/30'}"
							onclick={() => (selectedEpochId = entry.cohort.epochId)}
						>
							<div class="flex items-center justify-between gap-2">
								<span class="font-mono text-xs font-semibold text-base-content">
									Epoch #{entry.cohort.epochId}
								</span>
								<span class="badge badge-xs {entry.state.badgeClass}">{entry.state.label}</span>
							</div>
							<div class="mt-1 font-mono text-xs text-primary">
								{formatToken(entry.cohort.cohortBalance)} {launch.symbol}
							</div>
							<div class="mt-0.5 text-[11px] text-base-content/60">
								Window: {formatEpochDate(entry.cohort.windowStart)}
							</div>
						</button>
					{/each}
				</div>
			{:else}
				<p class="mt-3 text-xs text-base-content/65">
					No eligible 1-year reward periods for this wallet yet. Hold tokens for 365 days to claim a
					share of the 0.10% Holder Bonus ETH pool.
				</p>
			{/if}

			<div class="mt-4 space-y-3 border-t border-base-300 pt-3">
				{#if activeCohort?.committed || savedCommit}
					<div class="rounded-lg border border-primary/30 bg-primary/5 p-3 font-mono text-xs">
						<div class="text-primary">
							Step 1 locked in for Epoch #{selectedEpochId}. Wait 2 blocks (a few seconds), then
							claim your bonus before the 48h window closes.
						</div>
						{#if savedCommit}
							<div class="mt-2 flex flex-wrap items-center justify-between gap-2 text-[11px] text-base-content/70">
								<span>Saved salt:</span>
								<div class="flex items-center gap-1.5">
									<button
										type="button"
										class="btn btn-ghost btn-xs font-mono"
										data-testid="toggle-saved-salt"
										aria-pressed={showSavedSalt}
										aria-label={showSavedSalt ? 'Hide saved salt' : 'Show saved salt'}
										onclick={() => (showSavedSalt = !showSavedSalt)}
									>
										{showSavedSalt ? 'Hide' : 'Show'}
									</button>
									<button
										type="button"
										class="btn btn-ghost btn-xs font-mono"
										data-testid="copy-saved-salt"
										aria-label="Copy saved salt"
										onclick={() => copySecret(savedCommit.salt, 'saved')}
									>
										{copiedField === 'saved' ? 'Copied' : 'Copy'}
									</button>
								</div>
							</div>
							{#if showSavedSalt}
								<div
									data-testid="boost-saved-salt-value"
									class="mt-1 break-all rounded bg-base-200 px-2 py-1 text-[11px] text-base-content/85"
								>
									{savedCommit.salt}
								</div>
							{:else}
								<div
									data-testid="boost-saved-salt-value"
									aria-label="Saved commit salt hidden"
									class="mt-1 break-all rounded bg-base-200 px-2 py-1 text-[11px] text-base-content/60 select-none"
								>
									{MASKED_SECRET}
								</div>
							{/if}
						{:else}
							<div class="mt-2 flex items-center gap-1.5">
								<input
									type={showManualSalt ? 'text' : 'password'}
									autocomplete="off"
									spellcheck={false}
									class="input input-xs input-bordered w-full bg-base-200 font-mono text-xs"
									bind:value={manualSaltInput}
									data-testid="boost-manual-salt-input"
									aria-label="Commit salt"
									placeholder="Paste 32-byte commit salt (0x...)"
								/>
								<button
									type="button"
									class="btn btn-ghost btn-xs font-mono shrink-0"
									data-testid="toggle-manual-salt"
									aria-pressed={showManualSalt}
									aria-label={showManualSalt
										? 'Hide commit salt input'
										: 'Show commit salt input'}
									onclick={() => (showManualSalt = !showManualSalt)}
								>
									{showManualSalt ? 'Hide' : 'Show'}
								</button>
							</div>
						{/if}
					</div>

					<button
						class="btn btn-primary btn-sm w-full"
						disabled={busy}
						onclick={handleReveal}
					>
						{busy ? 'Claiming Bonus...' : `Step 2: Claim Holder Bonus (Epoch #${selectedEpochId})`}
					</button>
				{:else}
					<div class="space-y-2 font-mono text-[11px] text-base-content/70">
						<div class="flex flex-wrap items-center justify-between gap-2">
							<span>Salt (stored locally on commit):</span>
							<div class="flex items-center gap-1.5">
								<button
									type="button"
									class="btn btn-ghost btn-xs font-mono"
									data-testid="toggle-boost-salt"
									aria-pressed={showSalt}
									aria-label={showSalt ? 'Hide commit salt' : 'Show commit salt'}
									onclick={() => (showSalt = !showSalt)}
								>
									{showSalt ? 'Hide' : 'Show'}
								</button>
								<button
									type="button"
									class="btn btn-ghost btn-xs font-mono"
									data-testid="copy-boost-salt"
									aria-label="Copy commit salt"
									onclick={() => copySecret(saltHex, 'salt')}
								>
									{copiedField === 'salt' ? 'Copied' : 'Copy'}
								</button>
								<button
									type="button"
									class="btn btn-ghost btn-xs font-mono"
									disabled={busy}
									onclick={handleRegenerateSalt}
								>
									Regenerate Salt
								</button>
							</div>
						</div>
						{#if showSalt}
							<div data-testid="boost-salt-value" class="break-all rounded bg-base-200 px-2 py-1 text-base-content/85">
								{saltHex}
							</div>
						{:else}
							<div
								data-testid="boost-salt-value"
								aria-label="Commit salt hidden"
								class="break-all rounded bg-base-200 px-2 py-1 text-base-content/85 select-none"
							>
								{MASKED_SECRET}
							</div>
						{/if}
						{#if commitHashPreview}
							<div class="flex flex-wrap items-center justify-between gap-2">
								<span>Commit hash preview (Epoch #{selectedEpochId}):</span>
								<button
									type="button"
									class="btn btn-ghost btn-xs font-mono"
									data-testid="toggle-commit-hash"
									aria-pressed={showCommitHash}
									aria-label={showCommitHash
										? 'Hide commit hash preview'
										: 'Show commit hash preview'}
									onclick={() => (showCommitHash = !showCommitHash)}
								>
									{showCommitHash ? 'Hide' : 'Show'}
								</button>
							</div>
							{#if showCommitHash}
								<div data-testid="boost-commit-hash-value" class="break-all text-base-content/60">
									keccak256(abi.encode(holder, {selectedEpochId}, salt)): {commitHashPreview}
								</div>
							{:else}
								<div
									data-testid="boost-commit-hash-value"
									aria-label="Commit hash preview hidden"
									class="break-all text-base-content/60 select-none"
								>
									{MASKED_SECRET}
								</div>
							{/if}
						{/if}
					</div>

					<button
						class="btn btn-accent btn-sm w-full"
						disabled={busy || (activeCohort !== null && parseBigIntSafe(activeCohort.cohortBalance) <= 0n)}
						onclick={handleCommit}
					>
						{busy ? 'Locking In Claim...' : `Step 1: Lock In Holder Bonus (Epoch #${selectedEpochId})`}
					</button>
				{/if}

				{#if errorMsg}
					<div class="rounded-lg border border-error/40 bg-error/10 p-2.5 text-xs text-error">
						{errorMsg}
					</div>
				{/if}

				{#if txHash}
					<div class="rounded-lg border border-primary/40 bg-primary/10 p-2.5 font-mono text-xs text-primary">
						Transaction confirmed:
						{#if txExplorerUrl}
							<a href={txExplorerUrl} target="_blank" rel="noreferrer" class="underline">{txHash}</a>
						{:else}
							{txHash}
						{/if}
					</div>
				{/if}
			</div>
		</div>
	{/if}
</section>
