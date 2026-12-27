<!-- apps/web/src/lib/components/CtoGovernanceSection.svelte -->
<script lang="ts">
	import { isAddress, zeroAddress, type Address, type Hex } from 'viem';

	import type {
		CtoProposalSummary,
		LaunchRow,
		LiveSuiteTelemetry,
		WalletPositionResponse
	} from '#lib/api.ts';
	import CreatorUpdateComposer from '#lib/components/CreatorUpdateComposer.svelte';
	import { ABIS } from '#lib/protocol/abis.ts';
	import {
		explorerAddressUrl,
		formatEth,
		formatToken,
		parseBigIntSafe,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	type RunTxFn = (
		label: string,
		address: Address,
		abi: (typeof ABIS)[keyof typeof ABIS],
		functionName: string,
		args?: readonly unknown[]
	) => Promise<Hex | null>;

	let {
		chainId,
		launch,
		live,
		walletPos = null,
		busyAction = null,
		runTx,
		onLocalError,
		onPublished
	}: {
		chainId: number;
		launch: LaunchRow;
		live: LiveSuiteTelemetry | null;
		walletPos?: WalletPositionResponse | null;
		busyAction?: string | null;
		runTx: RunTxFn;
		onLocalError: (msg: string) => void;
		onPublished?: () => void;
	} = $props();

	let newPayoutInput = $state('');
	let ctoCandidate = $state('');
	let voteProposalId = $state('1');
	let activeQuarter = $derived(Number.parseInt(live?.boostActiveQuarter ?? '0', 10) || 0);

	let isOwner = $derived(
		Boolean(
			wallet.address &&
				live?.ctoCurrentOwner &&
				wallet.address.toLowerCase() === live.ctoCurrentOwner.toLowerCase()
		)
	);
	let isPayoutRecipient = $derived(
		Boolean(
			wallet.address &&
				live?.ctoPayoutAddress &&
				wallet.address.toLowerCase() === live.ctoPayoutAddress.toLowerCase()
		)
	);
	let hasPendingPayout = $derived(
		Boolean(live?.ctoPendingPayoutAddress && live.ctoPendingPayoutAddress !== zeroAddress)
	);
	let fdcCreatorEthWei = $derived(parseBigIntSafe(live?.fdcCreatorEthBalance));
	let boostCreatorPoolWei = $derived(parseBigIntSafe(live?.boostCreatorPool));

	let pendingCurveWei = $derived(parseBigIntSafe(walletPos?.pendingCurvePayout));
	let pendingDexWei = $derived(parseBigIntSafe(walletPos?.pendingDexPayout));
	let hasPullPayout = $derived(pendingCurveWei > 0n || pendingDexWei > 0n);

	let proposals = $derived<CtoProposalSummary[]>(live?.ctoProposals ?? []);
	let proposalCards = $derived(
		proposals.map((prop) => ({
			prop,
			badge: proposalBadge(prop.status),
			candidateUrl: explorerAddressUrl(chainId, prop.candidate)
		}))
	);
	let effectiveNowSec = $derived.by(() => {
		const ts = Number(live?.chainTimestamp ?? '0');
		return Number.isFinite(ts) && ts > 0 ? ts : Math.floor(Date.now() / 1000);
	});

	let pendingPayoutUnlockLabel = $derived.by(() => {
		const sec = Number(live?.ctoPendingPayoutExecuteAfter ?? '0');
		if (!Number.isFinite(sec) || sec <= 0) return 'TBD';
		return new Date(sec * 1000).toLocaleString(undefined, {
			month: 'short',
			day: 'numeric',
			hour: '2-digit',
			minute: '2-digit'
		});
	});

	function proposalBadge(status: string): { label: string; cls: string } {
		switch (status) {
			case 'active':
				return { label: 'ACTIVE', cls: 'badge-accent' };
			case 'executable':
				return { label: 'EXECUTABLE', cls: 'badge-primary' };
			case 'executed':
				return { label: 'EXECUTED', cls: 'badge-neutral' };
			case 'expired':
				return { label: 'EXPIRED > 7d', cls: 'badge-warning' };
			case 'superseded':
				return { label: 'SUPERSEDED', cls: 'badge-ghost' };
			case 'defeated':
				return { label: 'DEFEATED', cls: 'badge-error' };
			default:
				return { label: status.toUpperCase(), cls: 'badge-ghost' };
		}
	}

	function formatTimeRemaining(targetUnixStr: string): string {
		const target = Number(targetUnixStr);
		if (!Number.isFinite(target) || target <= 0) return 'TBD';
		const diff = target - effectiveNowSec;
		if (diff <= 0) {
			return new Date(target * 1000).toLocaleDateString(undefined, {
				month: 'short',
				day: 'numeric'
			});
		}
		const days = Math.floor(diff / 86_400);
		const hours = Math.floor((diff % 86_400) / 3600);
		if (days > 0) return `${days}d ${hours}h left`;
		const mins = Math.floor((diff % 3600) / 60);
		return `${hours}h ${mins}m left`;
	}

	async function queuePayout() {
		if (!isAddress(newPayoutInput)) {
			onLocalError('Enter a valid wallet address (0x...) for the new payout recipient.');
			return;
		}
		await runTx('queuePayout', launch.governor as Address, ABIS.ctoGovernor, 'queuePayoutAddress', [
			newPayoutInput as Address
		]);
	}

	async function proposeSuccessor() {
		if (!isAddress(ctoCandidate)) {
			onLocalError('Enter a valid wallet address (0x...) for the proposed new creator.');
			return;
		}
		await runTx('proposeSuccessor', launch.governor as Address, ABIS.ctoGovernor, 'proposeSuccessor', [
			ctoCandidate as Address
		]);
	}

	async function claimDexPendingPayout() {
		const target = walletPos?.dexPayoutContract as Address | null;
		if (!target || target === zeroAddress) {
			onLocalError('DEX payout contract address is unavailable for this launch.');
			return;
		}
		const abi = launch.venue === 0 ? ABIS.safeSuperHook : ABIS.uniswapV2Adapter;
		await runTx('claimDexPendingPayout', target, abi, 'claimPendingPayout', []);
	}
</script>

<section class="min-w-0 rounded-xl border border-base-300 bg-base-200 p-5">
	<div class="flex flex-wrap items-center justify-between gap-2">
		<div>
			<h2 class="text-base font-semibold text-base-content">Creator Tools & Community Takeover</h2>
			<p class="text-xs text-base-content/65">
				48-hour payout delay, quarterly progress updates, and community takeover voting.
			</p>
		</div>
		<span class="badge badge-neutral font-mono text-xs">
			Q{live?.boostActiveQuarter ?? '0'}: {live?.boostQuarterUpdates ?? '0'}/3 UPDATES
		</span>
	</div>

	{#if hasPullPayout}
		<div
			class="mt-4 space-y-2 rounded-lg border border-warning/45 bg-warning/10 p-3 text-xs"
			data-testid="pending-pull-payout-banner"
		>
			<div class="font-semibold text-warning">Unclaimed ETH Ready to Withdraw</div>
			<p class="text-base-content/80">
				ETH that could not be sent automatically (for example, to a Safe or smart wallet) is held
				safely on-chain for you to claim.
			</p>
			<div class="flex flex-wrap gap-2 pt-1">
				{#if pendingCurveWei > 0n}
					<button
						type="button"
						class="btn btn-warning btn-xs font-mono"
						disabled={busyAction !== null}
						onclick={() =>
							runTx(
								'claimCurvePendingPayout',
								launch.curve as Address,
								ABIS.bondingCurve,
								'claimPendingPayout',
								[]
							)}
					>
						Claim Curve ETH ({formatEth(pendingCurveWei, 4)} ETH)
					</button>
				{/if}
				{#if pendingDexWei > 0n}
					<button
						type="button"
						class="btn btn-warning btn-xs font-mono"
						disabled={busyAction !== null}
						onclick={claimDexPendingPayout}
					>
						Claim DEX ETH ({formatEth(pendingDexWei, 4)} ETH)
					</button>
				{/if}
			</div>
		</div>
	{/if}

	<div class="mt-4 space-y-1.5 rounded-lg border border-base-300 bg-base-100 p-3 font-mono text-xs">
		<div class="flex justify-between" title="Current token manager; no admin keys over trading or supply">
			<span class="text-base-content/60">Current Creator</span>
			<span>{shortenAddress(live?.ctoCurrentOwner ?? launch.deployer)}</span>
		</div>
		<div class="flex justify-between">
			<span class="text-base-content/60">Fee Payout Wallet</span>
			<span>{shortenAddress(live?.ctoPayoutAddress ?? launch.deployer)}</span>
		</div>
		<div class="flex justify-between">
			<span class="text-base-content/60">Creator Milestone Bonus</span>
			<span class="text-accent">{formatEth(live?.boostCreatorPool, 4)} ETH</span>
		</div>
		<div class="flex justify-between">
			<span class="text-base-content/60">Takeover Proposals</span>
			<span>{live?.ctoProposalCount ?? '0'}</span>
		</div>
	</div>

	<div class="mt-4 space-y-2">
		<button
			class="btn btn-sm btn-outline btn-primary w-full h-auto min-h-10 py-2 gap-2 justify-between"
			title="Withdraw accumulated creator ETH fees to the payout wallet"
			disabled={busyAction !== null || !isPayoutRecipient || fdcCreatorEthWei <= 0n}
			onclick={() =>
				runTx(
					'FDC.withdrawCreatorEth',
					launch.fdc as Address,
					ABIS.feeDisbursement,
					'withdrawCreatorEth',
					[]
				)}
		>
			<span class="flex min-w-0 flex-col items-start text-left">
				<span class="font-sans font-medium text-xs">Withdraw Creator Fees</span>
				<span class="font-mono text-[10px] opacity-60 truncate max-w-full">FDC.withdrawCreatorEth()</span>
			</span>
			<span class="shrink-0 font-mono text-xs">
				{formatEth(live?.fdcCreatorEthBalance, 4)} ETH
				{busyAction === 'FDC.withdrawCreatorEth' ? 'Pending...' : 'Claim'}
			</span>
		</button>

		<button
			class="btn btn-sm btn-outline btn-accent w-full h-auto min-h-10 py-2 gap-2 justify-between"
			title="Claim vested quarterly creator bonus ETH"
			disabled={busyAction !== null || !(isOwner || isPayoutRecipient) || boostCreatorPoolWei <= 0n}
			onclick={() =>
				runTx(
					'Boost.claimVestedCreatorBonus',
					launch.boost_vault as Address,
					ABIS.boostVault,
					'claimVestedCreatorBonus',
					[]
				)}
		>
			<span class="flex min-w-0 flex-col items-start text-left">
				<span class="font-sans font-medium text-xs">Claim Creator Milestone Bonus</span>
				<span class="font-mono text-[10px] opacity-60 truncate max-w-full">BoostVault.claimVestedCreatorBonus()</span>
			</span>
			<span class="shrink-0 font-mono text-xs">
				{formatEth(live?.boostCreatorPool, 4)} ETH
				{busyAction === 'Boost.claimVestedCreatorBonus' ? 'Pending...' : 'Claim'}
			</span>
		</button>
	</div>

	<div class="mt-4 space-y-3">
		<!-- Creator update (§7.5 structured attestation + sovereign raw fallback) -->
		<CreatorUpdateComposer
			{chainId}
			{launch}
			{activeQuarter}
			{isOwner}
			{busyAction}
			{runTx}
			{onLocalError}
			{onPublished}
		/>

		<!-- 48h payout safety delay -->
		<div class="space-y-1.5">
			<div class="text-xs font-medium text-base-content/80">Change Fee Payout Wallet</div>
			<div class="text-[11px] text-base-content/55">
				48-hour safety delay before the new wallet takes effect.
			</div>
			<div class="flex gap-2">
				<input
					type="text"
					class="input input-sm input-bordered flex-1 bg-base-100 font-mono text-xs"
					bind:value={newPayoutInput}
					placeholder="0x... new fee payout wallet"
				/>
				<button
					class="btn btn-sm btn-outline"
					title="Queue new payout wallet with 48-hour safety delay (CTOGovernor.queuePayoutAddress)"
					disabled={busyAction !== null || !isOwner}
					onclick={queuePayout}
				>
					Schedule
				</button>
			</div>
		</div>

		{#if hasPendingPayout}
			<div class="space-y-1.5 rounded-lg border border-warning/40 bg-warning/5 p-3 font-mono text-xs">
				<div class="text-xs font-medium text-base-content/80">Scheduled Payout Wallet (48-hour safety delay)</div>
				<div class="flex flex-wrap justify-between gap-1">
					<span class="text-base-content/60">New Wallet</span>
					<span class="break-all">{live?.ctoPendingPayoutAddress}</span>
				</div>
				<div class="flex flex-wrap justify-between gap-1">
					<span class="text-base-content/60">Ready after</span>
					<span>{pendingPayoutUnlockLabel}</span>
				</div>
				<button
					class="btn btn-sm btn-outline btn-warning mt-1 w-full"
					title="CTOGovernor.executePayoutAddress()"
					disabled={busyAction !== null}
					onclick={() =>
						runTx(
							'CTO.executePayoutAddress',
							launch.governor as Address,
							ABIS.ctoGovernor,
							'executePayoutAddress',
							[live?.ctoPendingPayoutAddress as Address]
						)}
				>
					{busyAction === 'CTO.executePayoutAddress' ? 'Applying...' : 'Apply New Payout Wallet'}
				</button>
				<p class="text-[11px] text-base-content/55">
					Anyone can apply this change once the 48-hour safety delay finishes.
				</p>
			</div>
		{/if}

		<!-- Community Takeover -->
		<div class="space-y-2.5 border-t border-base-300 pt-3">
			<div class="text-xs font-medium text-base-content/80">Community Takeover</div>
			<div class="text-[11px] text-base-content/60">
				Replace an inactive creator. Requires holding 14+ days, 0.5% average holdings (TWAB) to
				propose, and 10% to pass.
			</div>
			<div class="flex gap-2">
				<input
					type="text"
					class="input input-sm input-bordered flex-1 bg-base-100 font-mono text-xs"
					bind:value={ctoCandidate}
					placeholder="0x... proposed new creator wallet"
				/>
				<button
					class="btn btn-sm btn-outline btn-secondary"
					disabled={busyAction !== null}
					onclick={proposeSuccessor}
				>
					Propose
				</button>
			</div>

			{#if proposalCards.length > 0}
				<div class="space-y-2" data-testid="cto-proposal-cards">
					{#each proposalCards as card (card.prop.id)}
						<div class="rounded-lg border border-base-300 bg-base-100 p-3 font-mono text-xs">
							<div class="flex flex-wrap items-center justify-between gap-2">
								<span class="font-semibold text-base-content">Proposal #{card.prop.id}</span>
								<span class="badge badge-xs {card.badge.cls}">{card.badge.label}</span>
							</div>
							<div class="mt-1.5 flex flex-wrap justify-between gap-1 text-[11px]">
								<span class="text-base-content/60">Candidate</span>
								{#if card.candidateUrl}
									<a
										href={card.candidateUrl}
										target="_blank"
										rel="noreferrer"
										class="text-primary hover:underline"
									>
										{shortenAddress(card.prop.candidate)}
									</a>
								{:else}
									<span>{shortenAddress(card.prop.candidate)}</span>
								{/if}
							</div>
							<div class="mt-1 flex flex-wrap justify-between gap-2 text-[11px]">
								<span>
									For: <span class="text-primary">{formatToken(card.prop.forVotes)}</span>
								</span>
								<span>
									Against: <span class="text-error">{formatToken(card.prop.againstVotes)}</span>
								</span>
							</div>
							<div class="mt-1 text-[11px] text-base-content/60">
								{#if card.prop.status === 'active'}
									Vote ends: {formatTimeRemaining(card.prop.voteEndsAt)}
								{:else if card.prop.status === 'executable'}
									Execution window: {formatTimeRemaining(card.prop.expiresAt)}
								{:else if card.prop.status === 'expired'}
									7-day execution window elapsed
								{:else if card.prop.status === 'superseded'}
									Superseded by a newer takeover vote
								{:else if card.prop.status === 'executed'}
									Creator role transferred to new wallet
								{:else}
									Did not pass majority approval
								{/if}
							</div>

							{#if card.prop.status === 'active' || card.prop.status === 'executable'}
								<div class="mt-2.5 flex flex-wrap gap-1.5">
									{#if card.prop.status === 'active'}
										<button
											type="button"
											class="btn btn-primary btn-xs flex-1"
											disabled={busyAction !== null}
											onclick={() =>
												runTx(
													`voteFor-${card.prop.id}`,
													launch.governor as Address,
													ABIS.ctoGovernor,
													'castVote',
													[BigInt(card.prop.id), true]
												)}
										>
											Vote For
										</button>
										<button
											type="button"
											class="btn btn-error btn-xs flex-1"
											disabled={busyAction !== null}
											onclick={() =>
												runTx(
													`voteAgainst-${card.prop.id}`,
													launch.governor as Address,
													ABIS.ctoGovernor,
													'castVote',
													[BigInt(card.prop.id), false]
												)}
										>
											Vote Against
										</button>
									{/if}
									{#if card.prop.status === 'executable'}
										<button
											type="button"
											class="btn btn-secondary btn-xs w-full"
											disabled={busyAction !== null}
											onclick={() =>
												runTx(
													`execute-${card.prop.id}`,
													launch.governor as Address,
													ABIS.ctoGovernor,
													'executeProposal',
													[BigInt(card.prop.id)]
												)}
										>
											Execute Proposal #{card.prop.id}
										</button>
									{/if}
								</div>
							{/if}
						</div>
					{/each}
				</div>
			{:else}
				<div class="flex gap-2">
					<input
						type="number"
						min="1"
						class="input input-sm input-bordered w-24 bg-base-100 font-mono text-xs"
						bind:value={voteProposalId}
						aria-label="Proposal ID"
					/>
					<button
						class="btn btn-sm btn-primary flex-1"
						disabled={busyAction !== null}
						onclick={() =>
							runTx('voteFor', launch.governor as Address, ABIS.ctoGovernor, 'castVote', [
								BigInt(voteProposalId || '1'),
								true
							])}
					>
						Vote For
					</button>
					<button
						class="btn btn-sm btn-error flex-1"
						disabled={busyAction !== null}
						onclick={() =>
							runTx('voteAgainst', launch.governor as Address, ABIS.ctoGovernor, 'castVote', [
								BigInt(voteProposalId || '1'),
								false
							])}
					>
						Vote Against
					</button>
					<button
						class="btn btn-sm btn-outline btn-secondary"
						disabled={busyAction !== null}
						onclick={() =>
							runTx(
								'executeProposal',
								launch.governor as Address,
								ABIS.ctoGovernor,
								'executeProposal',
								[BigInt(voteProposalId || '1')]
							)}
					>
						Execute
					</button>
				</div>
			{/if}
		</div>
	</div>
</section>
