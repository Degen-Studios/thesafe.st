<!-- apps/web/src/lib/components/ProtocolActionsPanel.svelte -->
<script lang="ts">
	import type { Address, Hex } from 'viem';

	import type { LaunchRow, LiveSuiteTelemetry, WalletPositionResponse } from '#lib/api.ts';
	import CtoGovernanceSection from '#lib/components/CtoGovernanceSection.svelte';
	import { ABIS } from '#lib/protocol/abis.ts';
	import {
		explorerTxUrl,
		formatEth,
		formatToken,
		getPublicClient
	} from '#lib/protocol/chains.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let {
		chainId,
		launch,
		live,
		walletPos = null,
		onSuccess
	}: {
		chainId: number;
		launch: LaunchRow;
		live: LiveSuiteTelemetry | null;
		walletPos?: WalletPositionResponse | null;
		onSuccess?: () => void;
	} = $props();

	let busyAction = $state<string | null>(null);
	let lastTx = $state<Hex | null>(null);
	let lastTxUrl = $derived(lastTx ? explorerTxUrl(chainId, lastTx) : null);
	let errorMsg = $state<string | null>(null);
	let sweepEpochId = $state('0');

	async function runTx(
		label: string,
		address: Address,
		abi: (typeof ABIS)[keyof typeof ABIS],
		functionName: string,
		args: readonly unknown[] = []
	): Promise<Hex | null> {
		errorMsg = null;
		lastTx = null;
		if (!wallet.isConnected || !wallet.address) {
			errorMsg = 'Connect your wallet to run on-chain maintenance actions.';
			return null;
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
			return hash;
		} catch (err) {
			errorMsg = decodeProtocolError(err, `${label} failed.`);
			return null;
		} finally {
			busyAction = null;
		}
	}
</script>

<div class="grid gap-5 lg:grid-cols-2">
	<!-- Permissionless Protocol Cranks -->
	<section class="min-w-0 rounded-xl border border-base-300 bg-base-200 p-5">
		<div class="flex items-center justify-between">
			<div>
				<h2 class="text-base font-semibold text-base-content">Public Maintenance Actions</h2>
				<p class="text-xs text-base-content/65">
					Anyone can trigger these automatic contract steps. No admin keys exist.
				</p>
			</div>
			<span class="badge badge-outline font-mono text-xs">OPEN TO ANYONE</span>
		</div>

		<div class="mt-4 grid grid-cols-2 gap-2 font-mono text-xs">
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5" title="FeeDisbursementContract (FDC) protocol-owned liquidity ETH">
				<div class="text-base-content/60">Liquidity Reserve (ETH)</div>
				<div class="mt-0.5 text-sm text-primary">{formatEth(live?.fdcPolEthBalance, 4)} ETH</div>
			</div>
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5" title="T1 AutonomousTreasury ETH balance">
				<div class="text-base-content/60">Token Treasury</div>
				<div class="mt-0.5 text-sm text-primary">{formatEth(live?.treasuryBalance, 4)} ETH</div>
			</div>
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5" title="Current creator fee window percentage">
				<div class="text-base-content/60">Creator Fee Share</div>
				<div class="mt-0.5 text-sm text-base-content">
					{Number(live?.fdcCreatorFeeWindowBps ?? '0') / 100}%
				</div>
			</div>
			<div class="rounded-lg border border-base-300 bg-base-100 p-2.5" title="BoostVault holder reward pool">
				<div class="text-base-content/60">Holder Reward Pool</div>
				<div class="mt-0.5 text-sm text-accent">{formatEth(live?.boostHolderPool, 4)} ETH</div>
			</div>
			<div class="col-span-2 rounded-lg border border-base-300 bg-base-100 p-2.5">
				<div class="flex items-center justify-between gap-2">
					<span class="text-base-content/60">Creator Fee Tokens Waiting to Convert</span>
					<span class="shrink-0 whitespace-nowrap text-sm text-base-content" data-testid="fdc-queued-tokens">
						{formatToken(live?.fdcPendingCreatorTokens ?? '0')} {launch.symbol}
					</span>
				</div>
				<div class="mt-0.5 text-[10px] text-base-content/55">
					Converted gradually within the 3.00% price impact cap whenever fees are collected.
				</div>
			</div>
		</div>

		<div class="mt-4 space-y-2">
			<button
				class="btn btn-sm btn-outline btn-primary w-full h-auto min-h-10 py-2 gap-2 justify-between"
				title="Collect trading fees and split them between liquidity, treasury, and creator shares (FDC.collect)"
				disabled={busyAction !== null}
				onclick={() =>
					runTx('FDC.collect', launch.fdc as Address, ABIS.feeDisbursement, 'collect', [1n])}
			>
				<span class="flex min-w-0 flex-col items-start text-left">
					<span class="font-sans font-medium text-xs">Collect & Split Trading Fees</span>
					<span class="font-mono text-[10px] opacity-60 truncate max-w-full">FDC.collect(minEthOut=1)</span>
				</span>
				<span class="shrink-0 font-mono text-xs">{busyAction === 'FDC.collect' ? 'Pending...' : 'Run'}</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-primary w-full h-auto min-h-10 py-2 gap-2 justify-between"
				title="Pair queued ETH and tokens into permanently locked liquidity (FDC.addSealedLiquidity)"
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
				<span class="flex min-w-0 flex-col items-start text-left">
					<span class="font-sans font-medium text-xs">Add Permanent Liquidity</span>
					<span class="font-mono text-[10px] opacity-60 truncate max-w-full">FDC.addSealedLiquidity()</span>
				</span>
				<span class="shrink-0 font-mono text-xs">{busyAction === 'FDC.addSealedLiquidity' ? 'Pending...' : 'Run'}</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-secondary w-full h-auto min-h-10 py-2 gap-2 justify-between"
				title="Execute the next automatic treasury buyback or liquidity step (AutonomousTreasury.executeTreasuryAction)"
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
				<span class="flex min-w-0 flex-col items-start text-left">
					<span class="font-sans font-medium text-xs">Run Scheduled Treasury Action</span>
					<span class="font-mono text-[10px] opacity-60 truncate max-w-full">AutonomousTreasury.executeTreasuryAction()</span>
				</span>
				<span class="shrink-0 font-mono text-xs">{busyAction === 'T3.executeTreasuryAction' ? 'Pending...' : 'Run'}</span>
			</button>

			<button
				class="btn btn-sm btn-outline btn-warning w-full h-auto min-h-10 py-2 gap-2 justify-between"
				title="Check whether recent sell volume should pause treasury buys for 1 hour (spot trading never pauses)"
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
				<span class="flex min-w-0 flex-col items-start text-left">
					<span class="font-sans font-medium text-xs">Check Sell-Spike Protection</span>
					<span class="font-mono text-[10px] opacity-60 truncate max-w-full">AutonomousTreasury.pokeCircuitBreaker()</span>
				</span>
				<span class="shrink-0 font-mono text-xs">{busyAction === 'T2.pokeCircuitBreaker' ? 'Pending...' : 'Check'}</span>
			</button>

			{#if launch.venue === 1}
				<button
					class="btn btn-sm btn-outline w-full h-auto min-h-10 py-2 gap-2 justify-between"
					title="Forward accumulated Uniswap V2 trading fees to the fee distributor"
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
					<span class="flex min-w-0 flex-col items-start text-left">
						<span class="font-sans font-medium text-xs">Claim Escrowed Uniswap V2 Fees</span>
						<span class="font-mono text-[10px] opacity-60 truncate max-w-full">UniswapV2Adapter.claimEscrowedFees()</span>
					</span>
					<span class="shrink-0 font-mono text-xs">{busyAction === 'V2.claimEscrowedFees' ? 'Pending...' : 'Run'}</span>
				</button>
			{/if}

			<div class="flex items-stretch gap-2 pt-1">
				<input
					type="number"
					min="0"
					class="input input-bordered h-auto w-20 bg-base-100 font-mono text-xs"
					bind:value={sweepEpochId}
					aria-label="Expired reward round number"
					title="Reward round (epoch) number"
				/>
				<button
					class="btn btn-sm btn-outline min-w-0 flex-1 h-auto min-h-10 py-2 gap-2 justify-between"
					title="Return unclaimed ETH from an expired holder reward round back to the pool"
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
					<span class="flex min-w-0 flex-col items-start text-left">
						<span class="font-sans font-medium text-xs">Clear Expired Reward Round #{sweepEpochId}</span>
						<span class="font-mono text-[10px] opacity-60 truncate max-w-full">BoostVault.sweepExpiredEpoch({sweepEpochId})</span>
					</span>
					<span class="shrink-0 font-mono text-xs">
						{busyAction === 'BoostVault.sweepExpiredEpoch' ? 'Pending...' : 'Run'}
					</span>
				</button>
			</div>
		</div>
	</section>

	<!-- CTO Governance & Creator Quarterly Qualifier -->
	<CtoGovernanceSection
		{chainId}
		{launch}
		{live}
		{walletPos}
		{busyAction}
		{runTx}
		onLocalError={(msg) => (errorMsg = msg)}
		onPublished={() => onSuccess?.()}
	/>
</div>

{#if errorMsg}
	<div class="mt-3 rounded-lg border border-error/40 bg-error/10 p-3 text-xs text-error">
		{errorMsg}
	</div>
{/if}

{#if lastTx}
	<div class="mt-3 rounded-lg border border-primary/40 bg-primary/10 p-3 font-mono text-xs text-primary">
		Transaction confirmed on-chain:
		{#if lastTxUrl}
			<a href={lastTxUrl} target="_blank" rel="noreferrer" class="underline">{lastTx}</a>
		{:else}
			{lastTx}
		{/if}
	</div>
{/if}
