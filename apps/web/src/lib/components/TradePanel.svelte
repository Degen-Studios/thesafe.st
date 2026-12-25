<!-- apps/web/src/lib/components/TradePanel.svelte -->
<script lang="ts">
	import { parseEther, type Address, type Hex } from 'viem';

	import type { LaunchRow, LiveSuiteTelemetry } from '#lib/api.ts';
	import { ABIS } from '#lib/protocol/abis.ts';
	import {
		estimateCurveBuy,
		estimateCurveSell,
		explorerTxUrl,
		formatEth,
		formatToken,
		getPublicClient,
		parseBigIntSafe,
		PROTOCOL_CONSTANTS
	} from '#lib/protocol/chains.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let {
		chainId,
		launch,
		live,
		sellableBalance = '0',
		onSuccess
	}: {
		chainId: number;
		launch: LaunchRow;
		live: LiveSuiteTelemetry | null;
		sellableBalance?: string;
		onSuccess?: () => void;
	} = $props();

	let side = $state<'buy' | 'sell'>('buy');
	// Default stays under the opening-phase cap so fresh Micro launches do not trip
	// the first-15-minute 0.25% max single buy limit.
	let amountInput = $state('0.002');
	let slippageBps = $state(100);
	let submitting = $state(false);
	let txHash = $state<Hex | null>(null);
	let errorMsg = $state<string | null>(null);
	let nowSec = $state(Math.floor(Date.now() / 1000));

	$effect(() => {
		const timer = setInterval(() => {
			nowSec = Math.floor(Date.now() / 1000);
		}, 1000);
		return () => clearInterval(timer);
	});

	let ethRaised = $derived(parseBigIntSafe(live?.ethRaised ?? launch.eth_raised));
	let gradTarget = $derived(
		parseBigIntSafe(
			live?.graduationTarget ??
				(launch.preset === 0
					? '6000000000000000000'
					: launch.preset === 2
						? '24000000000000000000'
						: '12000000000000000000')
		)
	);
	let gradPercent = $derived(
		gradTarget > 0n ? Math.min(100, Number((ethRaised * 10_000n) / gradTarget) / 100) : 0
	);
	let isGraduated = $derived(live?.graduated ?? launch.graduated);

	let parsedWei = $derived.by(() => {
		try {
			const trimmed = amountInput.trim();
			if (!trimmed) return 0n;
			return parseEther(trimmed);
		} catch {
			return 0n;
		}
	});

	let quote = $derived.by(() => {
		const vEth = parseBigIntSafe(live?.virtualEthReserve);
		const vTok = parseBigIntSafe(live?.virtualTokenReserve);
		if (parsedWei <= 0n || vEth <= 0n || vTok <= 0n) return null;
		return side === 'buy'
			? estimateCurveBuy(parsedWei, vEth, vTok, launch.buy_creator_fee_bps)
			: estimateCurveSell(parsedWei, vEth, vTok, launch.sell_creator_fee_bps);
	});

	let minOutWei = $derived.by(() => {
		if (!quote || quote.outputWei <= 0n) return 1n;
		const scaled = (quote.outputWei * BigInt(10_000 - slippageBps)) / 10_000n;
		return scaled > 0n ? scaled : 1n;
	});

	let belowDustFloor = $derived(side === 'buy' && parsedWei > 0n && parsedWei < PROTOCOL_CONSTANTS.minTradeWei);
	let txExplorerUrl = $derived(txHash ? explorerTxUrl(chainId, txHash) : null);
	let openingPhaseActive = $derived(
		!isGraduated &&
			launch.deployed_timestamp > 0 &&
			nowSec >= launch.deployed_timestamp &&
			nowSec - launch.deployed_timestamp < 15 * 60
	);

	async function submitTrade() {
		errorMsg = null;
		txHash = null;

		if (isGraduated) {
			errorMsg = 'This token has graduated from the bonding curve to its sealed DEX venue.';
			return;
		}
		if (!wallet.isConnected || !wallet.address) {
			errorMsg = 'Connect a wallet to execute bonding curve trades.';
			return;
		}
		if (wallet.chainId !== chainId) {
			await wallet.switchChain(chainId);
		}
		if (parsedWei <= 0n) {
			errorMsg = 'Enter a valid positive amount.';
			return;
		}
		if (belowDustFloor) {
			errorMsg = 'Minimum buy size is 0.0001 ETH (protocol dust floor).';
			return;
		}
		if (quote?.exceedsImpactCap) {
			errorMsg = 'Estimated price impact exceeds the permanent 3.00% single-trade cap.';
			return;
		}
		if (side === 'sell' && parsedWei > parseBigIntSafe(sellableBalance)) {
			errorMsg =
				'Amount exceeds your currently unlocked sellable balance (hard lockup linear ramp active).';
			return;
		}

		submitting = true;
		try {
			const publicClient = getPublicClient(chainId);
			const walletClient = wallet.getWalletClient(chainId);
			const curveAddr = launch.curve as Address;
			const tokenAddr = launch.token as Address;

			if (side === 'buy') {
				const { request } = await publicClient.simulateContract({
					address: curveAddr,
					abi: ABIS.bondingCurve,
					functionName: 'buy',
					args: [minOutWei],
					value: parsedWei,
					account: wallet.address
				});
				const hash = await walletClient.writeContract(request);
				txHash = hash;
				await publicClient.waitForTransactionReceipt({ hash });
			} else {
				const allowance = (await publicClient.readContract({
					address: tokenAddr,
					abi: ABIS.safeSuperToken,
					functionName: 'allowance',
					args: [wallet.address, curveAddr]
				})) as bigint;
				if (allowance < parsedWei) {
					const approveSim = await publicClient.simulateContract({
						address: tokenAddr,
						abi: ABIS.safeSuperToken,
						functionName: 'approve',
						args: [curveAddr, parsedWei],
						account: wallet.address
					});
					const approveHash = await walletClient.writeContract(approveSim.request);
					await publicClient.waitForTransactionReceipt({ hash: approveHash });
				}

				const { request } = await publicClient.simulateContract({
					address: curveAddr,
					abi: ABIS.bondingCurve,
					functionName: 'sell',
					args: [parsedWei, minOutWei],
					account: wallet.address
				});
				const hash = await walletClient.writeContract(request);
				txHash = hash;
				await publicClient.waitForTransactionReceipt({ hash });
			}
			onSuccess?.();
		} catch (err) {
			errorMsg = err instanceof Error ? err.message : 'Transaction reverted or rejected.';
		} finally {
			submitting = false;
		}
	}
</script>

<section class="rounded-xl border border-base-300 bg-base-200 p-5">
	<div class="flex items-center justify-between gap-2">
		<div>
			<h2 class="text-base font-semibold text-base-content">Bonding Curve & Graduation</h2>
			<p class="text-xs text-base-content/65">
				Exact constant-product curve with 0.0001 ETH floor and permanent 3.00% impact cap.
			</p>
		</div>
		<span class="badge font-mono text-xs {isGraduated ? 'badge-primary' : 'badge-accent'}">
			{isGraduated ? 'GRADUATED' : `${gradPercent.toFixed(1)}% TO DEX`}
		</span>
	</div>

	<div class="mt-4">
		<div class="mb-1 flex justify-between font-mono text-xs text-base-content/75">
			<span>Raised: {formatEth(ethRaised, 4)} ETH</span>
			<span>Target: {formatEth(gradTarget, 2)} ETH</span>
		</div>
		<progress class="progress progress-primary h-2.5 w-full" value={gradPercent} max="100"></progress>
	</div>

	{#if isGraduated}
		<div class="mt-4 rounded-lg border border-primary/30 bg-primary/10 p-3 text-xs text-base-content/90">
			Bonding curve completed. Liquidity has atomically migrated to the permanently sealed
			{launch.venue === 0 ? 'Uniswap V4 position' : 'Uniswap V2 burned LP pair'}.
		</div>
	{:else}
		<div class="mt-5 grid grid-cols-2 gap-2">
			<button
				class="btn btn-sm {side === 'buy' ? 'btn-primary' : 'btn-ghost border border-base-300'}"
				onclick={() => {
					side = 'buy';
					amountInput = '0.002';
					errorMsg = null;
				}}
			>
				Buy {launch.symbol}
			</button>
			<button
				class="btn btn-sm {side === 'sell' ? 'btn-error' : 'btn-ghost border border-base-300'}"
				onclick={() => {
					side = 'sell';
					amountInput = '1000';
					errorMsg = null;
				}}
			>
				Sell {launch.symbol}
			</button>
		</div>

		<div class="mt-4 space-y-3">
			{#if openingPhaseActive}
				<div class="rounded-lg border border-accent/40 bg-accent/10 p-2.5 text-xs text-base-content/85">
					Opening phase: the first 15 minutes after launch enforce a
					{(PROTOCOL_CONSTANTS.openingMaxTxBps / 100).toFixed(2)}% max single buy and a
					{(PROTOCOL_CONSTANTS.openingMaxWalletBps / 100).toFixed(2)}% max wallet. The 0.002 ETH
					default stays inside the single-trade cap.
				</div>
			{/if}

			<label class="block">
				<span class="mb-1 flex justify-between text-xs text-base-content/75">
					<span>{side === 'buy' ? 'Spend (ETH)' : `Sell (${launch.symbol})`}</span>
					{#if side === 'sell'}
						<span class="font-mono text-primary">
							Sellable now: {formatToken(sellableBalance)}
						</span>
					{/if}
				</span>
				<input
					type="text"
					inputmode="decimal"
					class="input input-bordered w-full bg-base-100 font-mono text-sm"
					bind:value={amountInput}
					placeholder={side === 'buy' ? '0.002' : '1000'}
				/>
			</label>

			<div class="flex items-center justify-between text-xs">
				<span class="text-base-content/70">Slippage Guard (`minOut &gt; 0`)</span>
				<div class="flex gap-1">
					{#each [50, 100, 200] as bps}
						<button
							type="button"
							class="btn btn-xs font-mono {slippageBps === bps ? 'btn-neutral' : 'btn-ghost'}"
							onclick={() => (slippageBps = bps)}
						>
							{(bps / 100).toFixed(1)}%
						</button>
					{/each}
				</div>
			</div>

			{#if quote}
				<div class="rounded-lg border border-base-300 bg-base-100 p-3 font-mono text-xs">
					<div class="flex justify-between">
						<span class="text-base-content/65">Est. Output</span>
						<span class="text-base-content">
							{side === 'buy'
								? `${formatToken(quote.outputWei)} ${launch.symbol}`
								: `${formatEth(quote.outputWei, 6)} ETH`}
						</span>
					</div>
					<div class="mt-1 flex justify-between">
						<span class="text-base-content/65">Price Impact</span>
						<span class={quote.exceedsImpactCap ? 'text-error' : 'text-primary'}>
							{(quote.priceImpactBps / 100).toFixed(2)}% / 3.00% max
						</span>
					</div>
				</div>
			{/if}

			{#if belowDustFloor}
				<p class="text-xs text-warning">
					Minimum order size is 0.0001 ETH (enforced on-chain).
				</p>
			{/if}

			<button
				class="btn w-full {side === 'buy' ? 'btn-primary' : 'btn-error'}"
				disabled={submitting || belowDustFloor || Boolean(quote?.exceedsImpactCap)}
				onclick={submitTrade}
			>
				{#if submitting}
					Confirming in Wallet...
				{:else if side === 'buy'}
					Buy {launch.symbol} on Curve
				{:else}
					Approve & Sell {launch.symbol}
				{/if}
			</button>

			{#if errorMsg}
				<div class="rounded-lg border border-error/40 bg-error/10 p-2.5 text-xs text-error">
					{errorMsg}
				</div>
			{/if}

			{#if txHash}
				<div class="rounded-lg border border-primary/40 bg-primary/10 p-2.5 font-mono text-xs text-primary">
					Trade confirmed:
					{#if txExplorerUrl}
						<a href={txExplorerUrl} target="_blank" rel="noreferrer" class="underline">{txHash.slice(0, 14)}...</a>
					{:else}
						{txHash.slice(0, 14)}...
					{/if}
				</div>
			{/if}
		</div>
	{/if}
</section>
