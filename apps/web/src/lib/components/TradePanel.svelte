<!-- apps/web/src/lib/components/TradePanel.svelte -->
<script lang="ts">
	import { formatEther, parseEther, type Address, type Hex } from 'viem';

	import type {
		LaunchRow,
		LiveSuiteTelemetry,
		SafetyVerification,
		WalletPositionResponse
	} from '#lib/api.ts';
	import TldrPanel from '#lib/components/TldrPanel.svelte';
	import { ABIS, DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import { ethInForNetTokens, type MaxBuyResult } from '#lib/protocol/buyQuote.ts';
	import { readLiveMaxBuy } from '#lib/protocol/maxBuyLive.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import {
		estimateCurveBuy,
		estimateCurveSell,
		explorerTxUrl,
		formatEth,
		formatToken,
		getPublicClient,
		parseBigIntSafe,
		PROTOCOL_CONSTANTS,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import {
		firstBuyAckKey,
		formatFullyUnlockedDate,
		formatUnlockDate,
		formatUnlockRampRange,
		hasFirstBuyAck,
		lockupDaysFromSeconds,
		setFirstBuyAck
	} from '#lib/protocol/disclosures.ts';
	import {
		buildSealedPoolExplorerUrl,
		buildUniswapSwapUrl,
		dexSwapCtaLabel
	} from '#lib/protocol/dexLinks.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let {
		chainId,
		launch,
		live,
		safety = null,
		walletPos = null,
		sellableBalance = '0',
		onSuccess
	}: {
		chainId: number;
		launch: LaunchRow;
		live: LiveSuiteTelemetry | null;
		safety?: SafetyVerification | null;
		walletPos?: WalletPositionResponse | null;
		sellableBalance?: string;
		onSuccess?: () => void;
	} = $props();

	let side = $state<'buy' | 'sell'>('buy');
	// Default stays under the opening-phase cap so fresh Micro launches do not trip
	// the first-15-minute 0.25% max single buy limit.
	let amountInput = $state('0.002');
	// Buy-side input mode: spend a fixed ETH amount, or request a token amount.
	let buyMode = $state<'eth' | 'token'>('eth');
	let tokenAmountInput = $state('');
	let slippageBps = $state(100);
	let submitting = $state(false);
	let txHash = $state<Hex | null>(null);
	let errorMsg = $state<string | null>(null);
	let nowSec = $state(Math.floor(Date.now() / 1000));

	// Max-buy state, filled live from chain reads when the user clicks Max.
	let maxLoading = $state(false);
	let maxResult = $state<MaxBuyResult | null>(null);
	let maxHints = $state<string[]>([]);
	// Non-blocking hint when a token-mode request exceeds the wallet cap room.
	let capHint = $state<string | null>(null);
	let capHintCounter = 0;

	// True when the connected wallet sits on a different chain than the viewed one.
	let walletMismatch = $derived(wallet.isConnected && wallet.chainId !== chainId);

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

	let vEth = $derived(parseBigIntSafe(live?.virtualEthReserve));
	let vTok = $derived(parseBigIntSafe(live?.virtualTokenReserve));

	function parseInputWei(raw: string): bigint {
		try {
			const trimmed = raw.trim();
			if (!trimmed) return 0n;
			return parseEther(trimmed);
		} catch {
			return 0n;
		}
	}

	let amountWei = $derived(parseInputWei(amountInput));
	let tokenAmountWei = $derived(parseInputWei(tokenAmountInput));

	// In token mode the ETH spend is the gross cost of buying the requested net
	// tokens; in ETH mode (and for sells) the parsed input is the amount itself.
	let ethCostWei = $derived.by(() => {
		if (side !== 'buy' || buyMode !== 'token' || tokenAmountWei <= 0n) return 0n;
		if (vEth <= 0n || vTok <= 0n) return 0n;
		return ethInForNetTokens(tokenAmountWei, vEth, vTok, launch.buy_creator_fee_bps);
	});

	// Buys use the ETH spend (ethCost in token mode); sells use the token input.
	let parsedWei = $derived(
		side === 'buy' ? (buyMode === 'token' ? ethCostWei : amountWei) : amountWei
	);

	let quote = $derived.by(() => {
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
	let effectiveSellableBalance = $derived(walletPos?.sellableBalance ?? sellableBalance);
	let pendingCurveWei = $derived(parseBigIntSafe(walletPos?.pendingCurvePayout));
	let pendingDexWei = $derived(parseBigIntSafe(walletPos?.pendingDexPayout));
	let swapUrl = $derived(buildUniswapSwapUrl(chainId, launch.token));
	let swapCtaLabel = $derived(dexSwapCtaLabel(chainId));
	let sealedPoolUrl = $derived(
		buildSealedPoolExplorerUrl(chainId, {
			venue: launch.venue,
			lpAdapter: launch.lp_adapter,
			v2Pair: launch.v2_pair,
			sealedPositionId: safety?.sealedPositionId ?? null,
			positionManager: DEPLOYED_MANIFESTS[chainId]?.chainConfig.positionManager ?? null
		})
	);
	let openingPhaseActive = $derived(
		!isGraduated &&
			launch.deployed_timestamp > 0 &&
			nowSec >= launch.deployed_timestamp &&
			nowSec - launch.deployed_timestamp < 15 * 60
	);

	// First-buy lockup acknowledgment (buy side only; never blocks sells).
	let lockupDays = $derived(lockupDaysFromSeconds(launch.lockup_period));
	let ackStorageKey = $derived(
		wallet.address ? firstBuyAckKey(chainId, launch.token, wallet.address) : null
	);
	// Bumped after writing the acknowledgment so the derived re-reads localStorage.
	let ackVersion = $state(0);
	let firstBuyAcked = $derived.by(() => {
		void ackVersion;
		if (!ackStorageKey) return true;
		return hasFirstBuyAck(ackStorageKey);
	});
	let firstBuyAckChecked = $state(false);
	let showFirstBuyAck = $derived(
		side === 'buy' && wallet.isConnected && wallet.address !== null && !firstBuyAcked
	);
	let buyBlockedByAck = $derived(showFirstBuyAck && !firstBuyAckChecked);
	let unlockDateLabel = $derived(
		side === 'buy' && launch.lockup_period > 0
			? formatUnlockDate(nowSec * 1000, launch.lockup_period)
			: null
	);
	let fullyUnlockedDateLabel = $derived(
		unlockDateLabel ? formatFullyUnlockedDate(nowSec * 1000, launch.lockup_period) : null
	);
	let unlockRampRange = $derived(formatUnlockRampRange(launch.lockup_period));

	// Non-blocking cap hint: warn (never block) when a token-mode request asks for
	// more tokens than the wallet's remaining phase allowance.
	$effect(() => {
		const req = ++capHintCounter;
		if (
			side !== 'buy' ||
			buyMode !== 'token' ||
			tokenAmountWei <= 0n ||
			!wallet.isConnected ||
			!wallet.address
		) {
			capHint = null;
			return;
		}
		const timer = setTimeout(() => {
			void (async () => {
				try {
					const client = getPublicClient(chainId);
					const tokenAddr = launch.token as Address;
					const [totalSupply, balance] = (await Promise.all([
						client.readContract({
							address: tokenAddr,
							abi: ABIS.safeSuperToken,
							functionName: 'totalSupply'
						}),
						client.readContract({
							address: tokenAddr,
							abi: ABIS.safeSuperToken,
							functionName: 'balanceOf',
							args: [wallet.address as Address]
						})
					])) as [bigint, bigint];
					if (req !== capHintCounter) return;
					const capBps = openingPhaseActive
						? PROTOCOL_CONSTANTS.openingMaxWalletBps
						: 100;
					const walletCapTokens = (totalSupply * BigInt(capBps)) / 10_000n;
					const room = balance >= walletCapTokens ? 0n : walletCapTokens - balance;
					capHint =
						tokenAmountWei > room
							? `Requested amount exceeds your remaining wallet allowance (~${formatToken(room)} ${launch.symbol} left). The buy would fail on-chain and cost only gas.`
							: null;
				} catch {
					if (req === capHintCounter) capHint = null;
				}
			})();
		}, 400);
		return () => clearTimeout(timer);
	});

	let maxDisabled = $derived(
		maxLoading || !wallet.isConnected || maxResult?.atCap === true || maxResult?.ethIn === 0n
	);
	let maxDisabledReason = $derived.by(() => {
		if (!wallet.isConnected) return 'Connect a wallet to use Max.';
		if (maxResult?.atCap) return 'You already hold the maximum allowed for this phase.';
		if (maxResult && maxResult.ethIn === 0n) {
			return maxResult.hints[0] ?? 'No buy is possible within the current caps right now.';
		}
		return null;
	});

	async function applyMaxBuy() {
		if (maxDisabled || !wallet.address) return;
		maxLoading = true;
		errorMsg = null;
		try {
			const result = await readLiveMaxBuy({
				chainId,
				token: launch.token as Address,
				curve: launch.curve as Address,
				account: wallet.address as Address,
				creatorFeeBps: launch.buy_creator_fee_bps,
				isGraduated,
				fallbackVirtualEth: vEth,
				fallbackVirtualToken: vTok
			});
			maxResult = result;
			maxHints = result.hints;
			if (result.ethIn > 0n && !result.atCap) {
				// Fill the input only; the user still confirms the trade.
				if (buyMode === 'token') {
					tokenAmountInput = formatEther(result.tokensOut);
				} else {
					amountInput = formatEther(result.ethIn);
				}
			}
		} catch {
			errorMsg = 'Could not read live caps right now. Try again.';
		} finally {
			maxLoading = false;
		}
	}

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
		if (walletMismatch) {
			errorMsg = `Switch your wallet to ${chainName(chainId)} before trading this token.`;
			return;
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
		if (side === 'sell' && parsedWei > parseBigIntSafe(effectiveSellableBalance)) {
			errorMsg =
				'Amount exceeds your currently unlocked sellable balance (hard lockup linear ramp active).';
			return;
		}
		if (buyBlockedByAck) {
			errorMsg = 'Confirm the first-buy lockup notice before buying.';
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
				// Re-check right before signing: the wallet chain can change mid-flow.
				if (wallet.chainId !== chainId) {
					errorMsg = `Wallet is on ${chainName(wallet.chainId)}, not ${chainName(chainId)}. Switch networks and try again.`;
					return;
				}
				const hash = await walletClient.writeContract(request);
				txHash = hash;
				await publicClient.waitForTransactionReceipt({ hash });
				if (wallet.address) {
					setFirstBuyAck(firstBuyAckKey(chainId, launch.token, wallet.address));
					ackVersion += 1;
					firstBuyAckChecked = false;
				}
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
					if (wallet.chainId !== chainId) {
						errorMsg = `Wallet is on ${chainName(wallet.chainId)}, not ${chainName(chainId)}. Switch networks and try again.`;
						return;
					}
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
				// Re-check right before signing: the wallet chain can change mid-flow.
				if (wallet.chainId !== chainId) {
					errorMsg = `Wallet is on ${chainName(wallet.chainId)}, not ${chainName(chainId)}. Switch networks and try again.`;
					return;
				}
				const hash = await walletClient.writeContract(request);
				txHash = hash;
				await publicClient.waitForTransactionReceipt({ hash });
			}
			onSuccess?.();
		} catch (err) {
			errorMsg = decodeProtocolError(err, 'Transaction reverted or rejected.');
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
		<div
			class="mt-4 space-y-3 rounded-lg border border-primary/35 bg-primary/10 p-4 text-xs text-base-content/90"
			data-testid="graduated-dex-panel"
		>
			<div class="flex flex-wrap items-center justify-between gap-2">
				<span class="font-semibold text-primary">
					Graduated to Permanently Sealed {launch.venue === 0 ? 'Uniswap V4 Pool' : 'Uniswap V2 Pair'}
				</span>
				<span class="badge badge-primary badge-xs font-mono">
					{safety?.lpSealed ? 'LP SEALED' : 'MIGRATED'}
				</span>
			</div>

			<div class="space-y-1 rounded-md border border-base-300 bg-base-100/80 p-2.5 font-mono text-[11px]">
				<div class="flex justify-between gap-2">
					<span class="text-base-content/60">Venue</span>
					<span>{launch.venue === 0 ? 'Uniswap V4 (SafeSuperHook 0x30CC)' : 'Uniswap V2 (LP Burned)'}</span>
				</div>
				{#if launch.venue === 0 && safety?.sealedPositionId}
					<div class="flex justify-between gap-2">
						<span class="text-base-content/60">Sealed Position NFT</span>
						<span class="text-primary">#{safety.sealedPositionId}</span>
					</div>
				{:else if launch.venue === 1 && launch.v2_pair}
					<div class="flex justify-between gap-2">
						<span class="text-base-content/60">V2 Pair</span>
						<span class="text-primary">{shortenAddress(launch.v2_pair)}</span>
					</div>
				{/if}
				<div class="flex justify-between gap-2">
					<span class="text-base-content/60">Spot Price Impact Cap</span>
					<span>3.00% max per swap</span>
				</div>
			</div>

			<div class="flex flex-wrap gap-2">
				{#if swapUrl}
					<a
						href={swapUrl}
						target="_blank"
						rel="noreferrer"
						class="btn btn-primary btn-sm flex-1 font-semibold"
						data-testid="uniswap-swap-cta"
					>
						{swapCtaLabel} &rarr;
					</a>
				{/if}
				{#if sealedPoolUrl}
					<a
						href={sealedPoolUrl}
						target="_blank"
						rel="noreferrer"
						class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
						data-testid="sealed-pool-link"
					>
						View Sealed {launch.venue === 0 ? 'Position' : 'Pair'}
					</a>
				{/if}
			</div>
		</div>
	{:else}
		<div class="mt-4">
			<TldrPanel lockupDays={lockupDays} compact />
		</div>

		<div class="mt-3 grid grid-cols-2 gap-2">
			<button
				class="btn btn-sm {side === 'buy' ? 'btn-primary' : 'btn-ghost border border-base-300'}"
				onclick={() => {
					side = 'buy';
					amountInput = '0.002';
					tokenAmountInput = '';
					maxResult = null;
					maxHints = [];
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
					tokenAmountInput = '';
					maxResult = null;
					maxHints = [];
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

			{#if side === 'buy'}
				<div class="grid grid-cols-2 gap-2">
					<button
						type="button"
						class="btn btn-xs {buyMode === 'eth' ? 'btn-neutral' : 'btn-ghost border border-base-300'}"
						onclick={() => {
							buyMode = 'eth';
							maxResult = null;
							maxHints = [];
						}}
					>
						Spend ETH
					</button>
					<button
						type="button"
						class="btn btn-xs {buyMode === 'token' ? 'btn-neutral' : 'btn-ghost border border-base-300'}"
						onclick={() => {
							buyMode = 'token';
							maxResult = null;
							maxHints = [];
						}}
					>
						Receive tokens
					</button>
				</div>
				<p class="text-xs text-base-content/65" data-testid="buy-mode-hint">
					{buyMode === 'token' ? 'Type how many tokens you want; we estimate the ETH cost.' : 'Type how much ETH to spend; we estimate the tokens you\'ll get.'} Same buy either way.
				</p>
			{/if}

			<label class="block">
				<span class="mb-1 flex justify-between text-xs text-base-content/75">
					<span>
						{side === 'sell'
							? `Sell (${launch.symbol})`
							: buyMode === 'token'
								? `Receive (${launch.symbol})`
								: 'Spend (ETH)'}
					</span>
					{#if side === 'sell'}
						<span class="font-mono text-primary">
							Sellable now: {formatToken(effectiveSellableBalance)}
						</span>
					{/if}
				</span>
				<div class="flex gap-2">
					{#if side === 'buy' && buyMode === 'token'}
						<input
							type="text"
							inputmode="decimal"
							class="input input-bordered w-full bg-base-100 font-mono text-sm"
							bind:value={tokenAmountInput}
							placeholder="0"
						/>
					{:else}
						<input
							type="text"
							inputmode="decimal"
							class="input input-bordered w-full bg-base-100 font-mono text-sm"
							bind:value={amountInput}
							placeholder={side === 'sell' ? '1000' : '0.002'}
						/>
					{/if}
					{#if side === 'buy'}
						<button
							type="button"
							class="btn btn-sm shrink-0 border border-base-300 font-mono text-xs"
							disabled={maxDisabled}
							title={maxDisabledReason ?? undefined}
							onclick={() => void applyMaxBuy()}
						>
							{maxLoading ? 'Reading...' : `Max (${openingPhaseActive ? '0.5' : '1'}%)`}
						</button>
					{/if}
				</div>
			</label>

			{#if maxDisabledReason}
				<p class="text-xs text-base-content/60">{maxDisabledReason}</p>
			{/if}

			{#if maxHints.length > 0}
				<ul class="space-y-0.5 text-xs text-base-content/65">
					{#each maxHints as hint (hint)}
						<li>{hint}</li>
					{/each}
				</ul>
			{/if}

			{#if side === 'buy' && buyMode === 'token' && ethCostWei > 0n}
				<p class="font-mono text-xs text-base-content/75">
					Estimated cost: {formatEth(ethCostWei, 6)} ETH
				</p>
			{/if}

			{#if capHint}
				<p class="text-xs text-warning">{capHint}</p>
			{/if}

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
						<span class="text-base-content/65">Token price impact</span>
						<span class={quote.exceedsImpactCap ? 'text-error' : 'text-primary'}>
							{(quote.priceImpactBps / 100).toFixed(2)}% / 3.00% max
						</span>
					</div>
						<p class="mt-1 text-[11px] leading-snug text-base-content/60" data-testid="price-impact-note">How much this trade moves the token's price, not a fee. Trades that would move it 3% or more are rejected.</p>
				</div>
			{/if}

			{#if belowDustFloor}
				<p class="text-xs text-warning">
					Minimum order size is 0.0001 ETH (enforced on-chain).
				</p>
			{/if}

			{#if unlockDateLabel}
				<p class="text-xs text-base-content/70">
						Locked for {lockupDays} days.{#if unlockRampRange} After that, your tokens unlock steadily until they are fully unlocked, {unlockRampRange} later (faster the longer you have held).{/if} A buy now starts unlocking {unlockDateLabel} and is fully unlocked by {fullyUnlockedDateLabel} at the latest. Nothing unlocks all at once.
				</p>
			{/if}

			{#if showFirstBuyAck}
				<label
					class="flex items-start gap-2 rounded-lg border border-warning/40 bg-warning/10 p-2.5 text-xs text-base-content/90"
					data-testid="first-buy-ack"
				>
					<input
						type="checkbox"
						class="checkbox checkbox-warning checkbox-xs mt-0.5 shrink-0"
						bind:checked={firstBuyAckChecked}
					/>
					<span>I understand tokens I buy are locked for {lockupDays} days{#if unlockRampRange}, then unlock steadily over {unlockRampRange}{/if}.</span>
				</label>
			{/if}

			{#if walletMismatch}
				<button
					class="btn btn-warning w-full"
					onclick={() => void wallet.switchChain(chainId)}
				>
					Switch wallet to {chainName(chainId)}
				</button>
			{:else}
				<button
					class="btn w-full {side === 'buy' ? 'btn-primary' : 'btn-error'}"
					disabled={submitting || belowDustFloor || Boolean(quote?.exceedsImpactCap) || buyBlockedByAck}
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
			{/if}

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

	{#if pendingCurveWei > 0n || pendingDexWei > 0n}
		<div class="mt-3 rounded-lg border border-warning/40 bg-warning/10 p-2.5 text-xs text-warning">
			You have {formatEth(pendingCurveWei + pendingDexWei, 4)} ETH queued in pull-fallback payouts.
			Claim it below in the CTO Governance &amp; Creator Panel.
		</div>
	{/if}
</section>
