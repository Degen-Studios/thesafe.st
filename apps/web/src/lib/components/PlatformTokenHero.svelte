<!-- apps/web/src/lib/components/PlatformTokenHero.svelte -->
<script lang="ts">
	import { getLaunchDetail, type LaunchRow } from '#lib/api.ts';
	import { chainName } from '#lib/protocol/chainNames.ts';
	import {
		CURVE_PRESETS,
		formatEth,
		PLATFORM_TOKEN_ADDRESS,
		parseBigIntSafe,
		shortenAddress
	} from '#lib/protocol/chains.ts';
	import { isPlatformToken, knownPlatformLaunch, PLATFORM_TOKEN_LABEL } from '#lib/protocol/explorePin.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let { launches }: { launches: LaunchRow[] } = $props();

	// Prefer the $SAFEST deployment on the selected chain, then Base, then known data.
	let row = $derived.by(() => {
		const safest = [...launches, ...(fetchedRow ? [fetchedRow] : [])].filter((l) => isPlatformToken(l.token));
		return (
			safest.find((l) => l.chain_id === wallet.selectedChainId) ??
			safest.find((l) => l.chain_id === 8453) ??
			safest[0] ??
			knownPlatformLaunch(wallet.selectedChainId) ??
			knownPlatformLaunch(8453)
		);
	});

	// The Explore list only carries $SAFEST rows for the filtered chains, so fetch
	// the selected chain's $SAFEST row when the list does not include it.
	let fetchedRow = $state<LaunchRow | null>(null);
	$effect(() => {
		const id = wallet.selectedChainId;
		if (launches.some((l) => isPlatformToken(l.token) && l.chain_id === id)) {
			fetchedRow = null;
			return;
		}
		let cancelled = false;
		getLaunchDetail(id, PLATFORM_TOKEN_ADDRESS)
			.then((d) => {
				if (!cancelled && d.launch && isPlatformToken(d.launch.token)) fetchedRow = d.launch;
			})
			.catch(() => {
				if (!cancelled) fetchedRow = null;
			});
		return () => {
			cancelled = true;
		};
	});

	let raised = $derived(parseBigIntSafe(row?.eth_raised));
	let progress = $derived.by(() => {
		if (!row) return 0;
		if (row.graduated) return 100;
		const preset = CURVE_PRESETS.find((p) => p.preset === row?.preset) ?? CURVE_PRESETS[1];
		const target = BigInt(preset.targetEth) * 10n ** 18n;
		return Math.min(100, Number((raised * 10_000n) / target) / 100);
	});

	let copied = $state(false);
	let copyTimer: ReturnType<typeof setTimeout> | null = null;
	async function copyCa() {
		try {
			await navigator.clipboard.writeText(row?.token ?? PLATFORM_TOKEN_ADDRESS);
			copied = true;
			if (copyTimer !== null) clearTimeout(copyTimer);
			copyTimer = setTimeout(() => {
				copied = false;
				copyTimer = null;
			}, 1500);
		} catch {
			// Clipboard unavailable: silently no-op.
		}
	}
</script>

{#if row}
	<section
		class="rounded-2xl border border-primary/40 bg-gradient-to-r from-primary/10 via-base-200 to-base-200 p-4 sm:p-5"
		data-testid="platform-hero"
		aria-label="Pinned $SAFEST token"
	>
		<div class="flex flex-col gap-4 sm:flex-row sm:items-center">
			<div class="flex min-w-0 flex-1 items-center gap-3 sm:gap-4">
				<img
					src="/tokens/safest/logo.svg"
					alt="$SAFEST logo"
					width="56"
					height="56"
					class="h-12 w-12 shrink-0 rounded-xl sm:h-14 sm:w-14"
				/>
				<div class="min-w-0">
					<div class="flex flex-wrap items-center gap-1.5">
						<span class="truncate text-lg font-bold text-base-content">{row.name}</span>
						<span class="font-mono text-sm text-primary">$SAFEST</span>
						<span class="badge badge-xs badge-outline border-primary/40 font-mono text-primary">PINNED</span>
						<span class="badge badge-xs badge-outline border-base-content/30 font-mono text-base-content/70">
							{PLATFORM_TOKEN_LABEL}
						</span>
					</div>
					<div class="mt-1 flex flex-wrap items-center gap-1.5 font-mono text-[11px]">
						<span class="badge badge-ghost badge-xs">Chain: {chainName(row.chain_id)}</span>
						<span class="badge badge-xs font-mono {row.graduated ? 'badge-primary' : 'badge-accent'}">
							{row.graduated ? 'SEALED LP' : 'CURVE'}
						</span>
						<button
							type="button"
							class="btn btn-ghost btn-xs border border-base-300 font-mono"
							data-testid="hero-copy-ca"
							aria-label="Copy $SAFEST contract address"
							onclick={copyCa}
						>
							{copied ? 'Copied' : 'CA: ' + shortenAddress(row.token)}
						</button>
					</div>
				</div>
			</div>

			<div class="w-full sm:w-64">
				<div class="mb-1 flex justify-between font-mono text-[11px] text-base-content/70">
					<span>Raised: {formatEth(raised, 3)} ETH</span>
					<span>{progress.toFixed(1)}%</span>
				</div>
				<progress class="progress progress-primary h-1.5 w-full" value={progress} max="100"></progress>
			</div>

			<a
				href={'/token/' + row.chain_id + '/' + row.token}
				class="btn btn-primary btn-sm shrink-0 font-semibold"
				data-testid="hero-inspect"
			>
				Trade &amp; Verify &rarr;
			</a>
		</div>
	</section>
{/if}
