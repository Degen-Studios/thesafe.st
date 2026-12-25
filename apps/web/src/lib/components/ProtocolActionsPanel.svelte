<!-- apps/web/src/lib/components/ProtocolActionsPanel.svelte -->
<script lang="ts">
	import { isAddress, keccak256, stringToHex, zeroAddress, type Address, type Hex } from 'viem';

	import type { LaunchRow, LiveSuiteTelemetry } from '#lib/api.ts';
	import { ABIS } from '#lib/protocol/abis.ts';
	import {
		explorerTxUrl,
		formatEth,
		getPublicClient,
		parseBigIntSafe,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let {
		chainId,
		launch,
		live,
		onSuccess
	}: {
		chainId: number;
		launch: LaunchRow;
		live: LiveSuiteTelemetry | null;
		onSuccess?: () => void;
	} = $props();

	let busyAction = $state<string | null>(null);
	let lastTx = $state<Hex | null>(null);
	let lastTxUrl = $derived(lastTx ? explorerTxUrl(chainId, lastTx) : null);
	let errorMsg = $state<string | null>(null);

	let sweepEpochId = $state('0');
	let updateNote = $state('');
	let newPayoutInput = $state('');
	let ctoCandidate = $state('');
	let voteProposalId = $state('1');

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

	async function runTx(
		label: string,
		address: Address,
		abi: (typeof ABIS)[keyof typeof ABIS],
		functionName: string,
		args: readonly unknown[] = []
	) {
		errorMsg = null;
		lastTx = null;
		if (!wallet.isConnected || !wallet.address) {
			errorMsg = 'Connect a browser wallet to invoke on-chain protocol actions.';
			return;
		}
		if (wallet.chainId !== chainId) {
			await wallet.switchChain(chainId);
		}
		busyAction = label;
		try {
			const publicClient = getPublicClient(chainId);
			const walletClient = wallet.getWalletClient(chainId);
			const { request } = await publicClient.simulateContract({
				address,
				abi,
				functionName,
				args,
				account: wallet.address
			});
			const hash = await walletClient.writeContract(request);
			lastTx = hash;
			await publicClient.waitForTransactionReceipt({ hash });
			onSuccess?.();
		} catch (err) {
			errorMsg = err instanceof Error ? err.message : `${label} failed.`;
		} finally {
			busyAction = null;
		}
	}

	async function postCreatorUpdate() {
		if (!updateNote.trim()) {
			errorMsg = 'Enter an update summary or IPFS CID to hash on-chain.';
			return;
		}
		const contentHash = keccak256(stringToHex(updateNote.trim()));
		await runTx('postUpdate', launch.boost_vault as Address, ABIS.boostVault, 'postUpdate', [
			contentHash
		]);
		updateNote = '';
	}

	async function queuePayout() {
		if (!isAddress(newPayoutInput)) {
			errorMsg = 'Enter a valid EVM payout address.';
			return;
		}
		await runTx('queuePayout', launch.governor as Address, ABIS.ctoGovernor, 'queuePayoutAddress', [
			newPayoutInput as Address
		]);
	}

	async function proposeSuccessor() {
		if (!isAddress(ctoCandidate)) {
			errorMsg = 'Enter a valid EVM address for the CTO successor candidate.';
			return;
		}
		await runTx('proposeSuccessor', launch.governor as Address, ABIS.ctoGovernor, 'proposeSuccessor', [
			ctoCandidate as Address
		]);
	}
</script>

<div class="grid gap-5 lg:grid-cols-2">
	<!-- Permissionless Protocol Cranks -->
	<section class="rounded-xl border border-base-300 bg-base-200 p-5">
		<div class="flex items-center justify-between">
			<div>
				<h2 class="text-base font-semibold text-base-content">Permissionless Protocol Actions</h2>
				<p class="text-xs text-base-content/65">
					Any wallet can trigger keyless FDC, T1/T3 treasury, and BoostVault cranks.
				</p>
			</div>
			<span class="badge badge-outline font-mono text-xs">KEYLESS</span>
		</div>

		<div class="mt-4 grid grid-cols-2 gap-2 font-mono text-xs">
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
				<div class="text-base-content/60">FDC POL ETH</div>
				<div class="mt-0.5 text-sm text-primary">{formatEth(live?.fdcPolEthBalance, 4)} ETH</div>
			</div>
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
				<div class="text-base-content/60">T1 Treasury</div>
				<div class="mt-0.5 text-sm text-primary">{formatEth(live?.treasuryBalance, 4)} ETH</div>
			</div>
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
				<div class="text-base-content/60">Creator Window</div>
				<div class="mt-0.5 text-sm text-base-content">
					{Number(live?.fdcCreatorFeeWindowBps ?? '0') / 100}%
				</div>
			</div>
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
				<div class="text-base-content/60">Holder Boost Pool</div>
				<div class="mt-0.5 text-sm text-accent">{formatEth(live?.boostHolderPool, 4)} ETH</div>
			</div>
		</div>

		<div class="mt-4 space-y-2">
			<button
				class="btn btn-sm btn-outline btn-primary w-full justify-between font-mono text-xs"
				disabled={busyAction !== null}
				onclick={() =>
					runTx('FDC.collect', launch.fdc as Address, ABIS.feeDisbursement, 'collect', [1n])}
			>
				<span>FDC.collect(minEthOut=1)</span>
				<span>{busyAction === 'FDC.collect' ? 'Pending...' : 'Run'}</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-primary w-full justify-between font-mono text-xs"
				disabled={busyAction !== null}
				onclick={() =>
					runTx(
						'FDC.addSealedLiquidity',
						launch.fdc as Address,
						ABIS.feeDisbursement,
						'addSealedLiquidity',
						[1n, 1n]
					)}
			>
				<span>FDC.addSealedLiquidity()</span>
				<span>{busyAction === 'FDC.addSealedLiquidity' ? 'Pending...' : 'Run'}</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-secondary w-full justify-between font-mono text-xs"
				disabled={busyAction !== null}
				onclick={() =>
					runTx(
						'T3.executeTreasuryAction',
						launch.treasury as Address,
						ABIS.autonomousTreasury,
						'executeTreasuryAction',
						[1n]
					)}
			>
				<span>AutonomousTreasury.executeTreasuryAction()</span>
				<span>{busyAction === 'T3.executeTreasuryAction' ? 'Pending...' : 'Run'}</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-warning w-full justify-between font-mono text-xs"
				disabled={busyAction !== null}
				onclick={() =>
					runTx(
						'T2.pokeCircuitBreaker',
						launch.treasury as Address,
						ABIS.autonomousTreasury,
						'pokeCircuitBreaker',
						[]
					)}
			>
				<span>AutonomousTreasury.pokeCircuitBreaker()</span>
				<span>{busyAction === 'T2.pokeCircuitBreaker' ? 'Pending...' : 'Check'}</span>
			</button>

			{#if launch.venue === 1}
				<button
					class="btn btn-sm btn-outline w-full justify-between font-mono text-xs"
					disabled={busyAction !== null}
					onclick={() =>
						runTx(
							'V2.claimEscrowedFees',
							launch.lp_adapter as Address,
							ABIS.uniswapV2Adapter,
							'claimEscrowedFees',
							[1n]
						)}
				>
					<span>UniswapV2Adapter.claimEscrowedFees()</span>
					<span>{busyAction === 'V2.claimEscrowedFees' ? 'Pending...' : 'Run'}</span>
				</button>
			{/if}

			<div class="flex gap-2 pt-1">
				<input
					type="number"
					min="0"
					class="input input-sm input-bordered w-24 bg-base-100 font-mono text-xs"
					bind:value={sweepEpochId}
					aria-label="Expired Boost epoch ID"
				/>
				<button
					class="btn btn-sm btn-outline flex-1 font-mono text-xs"
					disabled={busyAction !== null}
					onclick={() =>
						runTx(
							'BoostVault.sweepExpiredEpoch',
							launch.boost_vault as Address,
							ABIS.boostVault,
							'sweepExpiredEpoch',
							[BigInt(sweepEpochId || '0')]
						)}
				>
					BoostVault.sweepExpiredEpoch({sweepEpochId})
				</button>
			</div>
		</div>
	</section>

	<!-- CTO Governance & Creator Quarterly Qualifier -->
	<section class="rounded-xl border border-base-300 bg-base-200 p-5">
		<div class="flex items-center justify-between">
			<div>
				<h2 class="text-base font-semibold text-base-content">CTO Governance & Creator Panel</h2>
				<p class="text-xs text-base-content/65">
					48h payout timelock, quarterly 3-update qualifier, and TWAB community takeover.
				</p>
			</div>
			<span class="badge badge-neutral font-mono text-xs">
				Q{live?.boostActiveQuarter ?? '0'}: {live?.boostQuarterUpdates ?? '0'}/3 UPDATES
			</span>
		</div>

		<div class="mt-4 space-y-1.5 rounded-lg border border-base-300 bg-base-100 p-3 font-mono text-xs">
			<div class="flex justify-between">
				<span class="text-base-content/60">Current Owner</span>
				<span>{shortenAddress(live?.ctoCurrentOwner ?? launch.deployer)}</span>
			</div>
			<div class="flex justify-between">
				<span class="text-base-content/60">Payout Address</span>
				<span>{shortenAddress(live?.ctoPayoutAddress ?? launch.deployer)}</span>
			</div>
			<div class="flex justify-between">
				<span class="text-base-content/60">Creator Bonus Pool</span>
				<span class="text-accent">{formatEth(live?.boostCreatorPool, 4)} ETH</span>
			</div>
			<div class="flex justify-between">
				<span class="text-base-content/60">CTO Proposals</span>
				<span>{live?.ctoProposalCount ?? '0'}</span>
			</div>
		</div>

		<div class="mt-4 space-y-2">
			<button
				class="btn btn-sm btn-outline btn-primary w-full justify-between font-mono text-xs"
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
				<span>FDC.withdrawCreatorEth()</span>
				<span>
					{formatEth(live?.fdcCreatorEthBalance, 4)} ETH
					{busyAction === 'FDC.withdrawCreatorEth' ? 'Pending...' : 'Run'}
				</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-accent w-full justify-between font-mono text-xs"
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
				<span>BoostVault.claimVestedCreatorBonus()</span>
				<span>
					Creator Bonus Pool: {formatEth(live?.boostCreatorPool, 4)} ETH
					{busyAction === 'Boost.claimVestedCreatorBonus' ? 'Pending...' : 'Run'}
				</span>
			</button>
		</div>

		<div class="mt-4 space-y-3">
			<!-- Creator update -->
			<div class="space-y-1.5">
				<div class="flex justify-between text-xs">
					<span class="font-medium text-base-content/80">Creator Quarterly Update</span>
					<span class="text-base-content/60">Min 7d spacing, 3 per quarter</span>
				</div>
				<div class="flex gap-2">
					<input
						type="text"
						class="input input-sm input-bordered flex-1 bg-base-100 text-xs"
						bind:value={updateNote}
						placeholder="Release notes hash or IPFS CID..."
					/>
					<button
						class="btn btn-sm btn-accent"
						disabled={busyAction !== null || !isOwner}
						onclick={postCreatorUpdate}
					>
						Post Update
					</button>
				</div>
			</div>

			<!-- 48h Payout timelock -->
			<div class="space-y-1.5">
				<div class="text-xs font-medium text-base-content/80">Queue Payout Address (48h Timelock)</div>
				<div class="flex gap-2">
					<input
						type="text"
						class="input input-sm input-bordered flex-1 bg-base-100 font-mono text-xs"
						bind:value={newPayoutInput}
						placeholder="0x... new payout recipient"
					/>
					<button
						class="btn btn-sm btn-outline"
						disabled={busyAction !== null || !isOwner}
						onclick={queuePayout}
					>
						Queue
					</button>
				</div>
			</div>

			{#if hasPendingPayout}
				<div class="space-y-1.5 rounded-lg border border-warning/40 bg-warning/5 p-3 font-mono text-xs">
					<div class="text-xs font-medium text-base-content/80">Pending Payout Address (Timelocked)</div>
					<div class="flex flex-wrap justify-between gap-1">
						<span class="text-base-content/60">Address</span>
						<span class="break-all">{live?.ctoPendingPayoutAddress}</span>
					</div>
					<div class="flex flex-wrap justify-between gap-1">
						<span class="text-base-content/60">Executable after</span>
						<span>{pendingPayoutUnlockLabel}</span>
					</div>
					<button
						class="btn btn-sm btn-outline btn-warning mt-1 w-full"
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
						{busyAction === 'CTO.executePayoutAddress' ? 'Executing...' : 'Execute Pending Payout'}
					</button>
					<p class="text-[11px] text-base-content/55">
						Permissionless: anyone can crank the execution once the timelock elapses.
					</p>
				</div>
			{/if}

			<!-- Community Takeover (TWAB >= 14d age, 10% quorum) -->
			<div class="space-y-1.5 border-t border-base-300 pt-3">
				<div class="text-xs font-medium text-base-content/80">
					Community Takeover (14d min hold, 0.5% TWAB propose, 10% quorum)
				</div>
				<div class="flex gap-2">
					<input
						type="text"
						class="input input-sm input-bordered flex-1 bg-base-100 font-mono text-xs"
						bind:value={ctoCandidate}
						placeholder="0x... successor candidate"
					/>
					<button
						class="btn btn-sm btn-outline btn-secondary"
						disabled={busyAction !== null}
						onclick={proposeSuccessor}
					>
						Propose
					</button>
				</div>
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
							runTx('executeProposal', launch.governor as Address, ABIS.ctoGovernor, 'executeProposal', [
								BigInt(voteProposalId || '1')
							])}
					>
						Execute Proposal
					</button>
				</div>
			</div>
		</div>
	</section>
</div>

{#if errorMsg}
	<div class="mt-3 rounded-lg border border-error/40 bg-error/10 p-3 text-xs text-error">
		{errorMsg}
	</div>
{/if}

{#if lastTx}
	<div class="mt-3 rounded-lg border border-primary/40 bg-primary/10 p-3 font-mono text-xs text-primary">
		Action confirmed on-chain:
		{#if lastTxUrl}
			<a href={lastTxUrl} target="_blank" rel="noreferrer" class="underline">{lastTx}</a>
		{:else}
			{lastTx}
		{/if}
	</div>
{/if}
