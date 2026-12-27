<!-- apps/web/src/lib/components/UnlockTrackerCard.svelte -->
<script lang="ts">
	import type { Hex } from 'viem';

	import {
		getUnlockAlertStatus,
		setUnlockAlertPreference,
		type LaunchRow,
		type TradeRow,
		type UnlockAlertStatus,
		type WalletPositionResponse
	} from '#lib/api.ts';
	import { parseBigIntSafe } from '#lib/protocol/chains.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import {
		computeUnlockTrackerSummary,
		readWalletUnlockBuckets,
		unlockAlertSigningMessage,
		type RawUnlockBucket
	} from '#lib/protocol/unlockSchedule.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	// Per-wallet unlock tracker and XMTP alert opt-in for one token, shown inside
	// the sell side of the trade panel.
	let {
		chainId,
		launch,
		walletPos = null,
		trades = [],
		sellableBalance,
		nowSec
	}: {
		chainId: number;
		launch: LaunchRow;
		walletPos?: WalletPositionResponse | null;
		trades?: readonly TradeRow[];
		sellableBalance: string;
		nowSec: number;
	} = $props();

	// Lockup buckets, read on-chain when available and rebuilt from indexed buy
	// history on v1 contracts that do not expose bucketAt.
	let buckets = $state<readonly RawUnlockBucket[]>([]);
	let bucketSource = $state<'onchain' | 'trades'>('onchain');

	$effect(() => {
		if (!wallet.isConnected || !wallet.address) {
			buckets = [];
			return;
		}
		// Capture the address so the async closure keeps a non-null type.
		const addr = wallet.address;
		let cancelled = false;
		void (async () => {
			try {
				const result = await readWalletUnlockBuckets(
					chainId,
					launch.token,
					addr,
					launch.lockup_period,
					trades.length > 0 ? trades : undefined
				);
				if (!cancelled) {
					buckets = result.buckets;
					bucketSource = result.source;
				}
			} catch {
				if (!cancelled) buckets = [];
			}
		})();
		return () => {
			cancelled = true;
		};
	});

	let summary = $derived(
		computeUnlockTrackerSummary({
			totalBalanceWei: parseBigIntSafe(walletPos?.totalBalance ?? sellableBalance),
			sellableBalanceWei: parseBigIntSafe(sellableBalance),
			buckets,
			tenureSeconds: Number(parseBigIntSafe(walletPos?.tenureSeconds)),
			nowSec,
			symbol: launch.symbol,
			source: bucketSource
		})
	);

	// XMTP alert opt-in state, loaded silently and saved with a wallet signature.
	let alertStatus = $state<UnlockAlertStatus | null>(null);
	let alertsEnabled = $state(false);
	let alertSaving = $state(false);
	let alertError = $state<string | null>(null);

	$effect(() => {
		if (!wallet.isConnected || !wallet.address) {
			alertStatus = null;
			alertsEnabled = false;
			return;
		}
		// Capture the address so the async closure keeps a non-null type.
		const addr = wallet.address;
		let cancelled = false;
		void (async () => {
			try {
				const status = await getUnlockAlertStatus(chainId, launch.token, addr);
				if (!cancelled) {
					alertStatus = status;
					alertsEnabled = status.optedIn;
				}
			} catch {
				if (!cancelled) alertStatus = null;
			}
		})();
		return () => {
			cancelled = true;
		};
	});

	async function toggleAlerts(event: Event) {
		const input = event.target as HTMLInputElement;
		const action: 'opt_in' | 'opt_out' = input.checked ? 'opt_in' : 'opt_out';
		if (!wallet.address) {
			input.checked = !input.checked;
			return;
		}
		alertSaving = true;
		alertError = null;
		try {
			const timestamp = Math.floor(Date.now() / 1000);
			const message = unlockAlertSigningMessage({
				action,
				chainId,
				token: launch.token,
				wallet: wallet.address,
				timestamp
			});
			const signature = (await wallet.getWalletClient(chainId).signMessage({
				account: wallet.address,
				message
			})) as Hex;
			alertStatus = await setUnlockAlertPreference(chainId, launch.token, wallet.address, {
				action,
				timestamp,
				signature
			});
			alertsEnabled = alertStatus.optedIn;
		} catch (err) {
			input.checked = !input.checked;
			alertError = decodeProtocolError(err, 'Could not save your alert preference.');
		} finally {
			alertSaving = false;
		}
	}
</script>

<section class="rounded-lg border border-base-300 bg-base-100 p-3.5" data-testid="unlock-tracker-card">
	<div class="text-xs font-semibold text-base-content">Your unlock tracker</div>
	<p class="mt-1.5 text-xs leading-relaxed text-base-content/85" data-testid="unlock-tracker-headline">
		{summary.headline}
	</p>
	{#if summary.countdownLabel}
		<p class="mt-1 font-mono text-xs text-primary" data-testid="unlock-tracker-countdown">
			Next unlock in {summary.countdownLabel}
		</p>
	{/if}
	<p class="mt-1.5 text-[11px] leading-snug text-base-content/55">
		{summary.source === 'onchain'
			? 'Schedule read live from on-chain lock buckets.'
			: 'Schedule estimated from indexed buy history.'} Sellable balance is always verified on-chain.
	</p>

	<div class="mt-3 border-t border-base-300 pt-3" data-testid="unlock-alerts-section">
		<label class="flex items-center gap-2.5">
			<input
				type="checkbox"
				class="toggle toggle-primary toggle-sm"
				data-testid="unlock-alerts-toggle"
				checked={alertsEnabled}
				disabled={alertSaving}
				onchange={toggleAlerts}
			/>
			<span class="text-xs font-semibold text-base-content">Notify me when unlocked</span>
		</label>
		<p class="mt-1.5 text-[11px] leading-snug text-base-content/60">
			Sends an XMTP message when tokens unlock: "Your X ${launch.symbol} are now unlocked." No links
			are ever included. Open thesafe.st yourself. Turn off anytime.
		</p>
		{#if alertStatus?.xmtpSenderAddress}
			<p class="mt-1 font-mono text-[11px] text-base-content/55" data-testid="unlock-alerts-sender">
				Verified sender: {alertStatus.xmtpSenderAddress}
			</p>
		{/if}
		{#if alertError}
			<p class="mt-1 text-[11px] text-error" data-testid="unlock-alerts-error">{alertError}</p>
		{/if}
	</div>
</section>