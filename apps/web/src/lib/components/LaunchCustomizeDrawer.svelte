<!-- apps/web/src/lib/components/LaunchCustomizeDrawer.svelte -->
<script lang="ts">
	import { PROTOCOL_CONSTANTS, V1_1_CURVE_PRESETS } from '#lib/protocol/chains.ts';

	let {
		open = $bindable(false),
		preset = $bindable<0 | 1 | 2>(1),
		lockupDays = $bindable<number>(7),
		buyCreatorFeeBps = $bindable<number>(100),
		sellCreatorFeeBps = $bindable<number>(100),
		venue = $bindable<0 | 1>(0),
		payoutAddress = $bindable(''),
		initialBuyEth = $bindable('0'),
		v2Supported,
		chainName
	}: {
		open?: boolean;
		preset?: 0 | 1 | 2;
		lockupDays?: number;
		buyCreatorFeeBps?: number;
		sellCreatorFeeBps?: number;
		venue?: 0 | 1;
		payoutAddress?: string;
		initialBuyEth?: string;
		v2Supported: boolean;
		chainName: string;
	} = $props();

	function resetToDefaults() {
		preset = 1;
		lockupDays = PROTOCOL_CONSTANTS.defaultLockupDays;
		buyCreatorFeeBps = PROTOCOL_CONSTANTS.defaultCreatorFeeBps;
		sellCreatorFeeBps = PROTOCOL_CONSTANTS.defaultCreatorFeeBps;
		venue = 0;
		payoutAddress = '';
		initialBuyEth = '0';
	}
</script>

<div class="rounded-xl border border-base-300 bg-base-200" data-testid="launch-customize-drawer">
	<button
		type="button"
		class="flex w-full items-center justify-between gap-3 rounded-xl p-4 text-left transition hover:bg-base-300/40"
		aria-expanded={open}
		onclick={() => (open = !open)}
	>
		<span>
			<span class="block text-sm font-semibold text-base-content">Customize settings (optional)</span>
			<span class="mt-0.5 block text-[11px] leading-snug text-base-content/60">
				Adjust funding goal, lockup length, creator fees, or first buy. Same built-in protections
				always apply (no curve skip).
			</span>
		</span>
		<span class="badge badge-outline badge-xs shrink-0 font-mono">{open ? 'OPEN' : 'CLOSED'}</span>
	</button>

	{#if open}
		<div class="space-y-4 border-t border-base-300 p-4">
			<div>
				<div class="mb-2 text-xs font-semibold text-base-content">Funding goal (curve size)</div>
				<div class="grid gap-2.5 sm:grid-cols-3">
					{#each V1_1_CURVE_PRESETS as item (item.key)}
						<button
							type="button"
							class="rounded-lg border p-3 text-left transition {preset === item.preset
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

			<div class="rounded-lg border border-base-300 bg-base-100 p-3.5">
				<div class="flex items-center justify-between text-xs">
					<span class="font-semibold text-base-content">Base lockup</span>
					<span class="font-mono font-bold text-primary">{lockupDays} days</span>
				</div>
				<input
					type="range"
					min={PROTOCOL_CONSTANTS.minLockupDays}
					max={PROTOCOL_CONSTANTS.maxLockupDays}
					step="1"
					class="range range-primary range-xs mt-2.5 w-full"
					bind:value={lockupDays}
				/>
				<p class="mt-1 text-[11px] text-base-content/60">
					Fast buying automatically stretches lockup up to 14 days.
				</p>
			</div>

			<div class="grid gap-4 sm:grid-cols-2">
				<div class="rounded-lg border border-base-300 bg-base-100 p-3.5">
					<div class="flex items-center justify-between text-xs">
						<span class="font-semibold text-base-content">Buy creator fee</span>
						<span class="font-mono text-primary">{(buyCreatorFeeBps / 100).toFixed(2)}%</span>
					</div>
					<input
						type="range"
						min="0"
						max={PROTOCOL_CONSTANTS.maxCreatorFeeBps}
						step="10"
						class="range range-accent range-xs mt-2.5 w-full"
						bind:value={buyCreatorFeeBps}
					/>
					<div class="mt-1 flex justify-between font-mono text-[10px] text-base-content/55">
						<span>0.00%</span>
						<span>1.00% default</span>
						<span>2.00% cap</span>
					</div>
				</div>

				<div class="rounded-lg border border-base-300 bg-base-100 p-3.5">
					<div class="flex items-center justify-between text-xs">
						<span class="font-semibold text-base-content">Sell creator fee</span>
						<span class="font-mono text-primary">{(sellCreatorFeeBps / 100).toFixed(2)}%</span>
					</div>
					<input
						type="range"
						min="0"
						max={PROTOCOL_CONSTANTS.maxCreatorFeeBps}
						step="10"
						class="range range-accent range-xs mt-2.5 w-full"
						bind:value={sellCreatorFeeBps}
					/>
					<div class="mt-1 flex justify-between font-mono text-[10px] text-base-content/55">
						<span>0.00%</span>
						<span>1.00% default</span>
						<span>2.00% cap</span>
					</div>
				</div>
			</div>

			<div>
				<div class="mb-2 text-xs font-semibold text-base-content">Graduation venue</div>
				<div class="grid gap-2.5 sm:grid-cols-2">
					<button
						type="button"
						class="rounded-lg border p-3 text-left transition {venue === 0
							? 'border-primary bg-primary/10'
							: 'border-base-300 bg-base-100'}"
						onclick={() => (venue = 0)}
					>
						<div class="flex items-center justify-between">
							<span class="text-sm font-bold text-base-content">Uniswap V4</span>
							<span class="badge badge-primary badge-xs font-mono">PRIMARY</span>
						</div>
						<p class="mt-1 text-[11px] text-base-content/65">
							Permanent sealed pool, the default destination for every launch.
						</p>
					</button>

					<button
						type="button"
						disabled={!v2Supported}
						class="rounded-lg border p-3 text-left transition {!v2Supported
							? 'cursor-not-allowed border-base-300/60 bg-base-100/40 opacity-55'
							: venue === 1
								? 'border-primary bg-primary/10'
								: 'border-base-300 bg-base-100'}"
						onclick={() => (venue = 1)}
					>
						<div class="flex items-center justify-between">
							<span class="text-sm font-bold text-base-content">Uniswap V2</span>
							<span class="badge badge-ghost badge-xs font-mono">
								{v2Supported ? 'FALLBACK' : 'NOT ON THIS CHAIN'}
							</span>
						</div>
						<p class="mt-1 text-[11px] text-base-content/65">
							{v2Supported
								? `Fallback pool on ${chainName} when V4 is unavailable.`
								: 'Uniswap V2 is not available on this chain.'}
						</p>
					</button>
				</div>
			</div>

			<div class="grid gap-4 sm:grid-cols-2">
				<label class="block">
					<span class="mb-1.5 block text-xs font-semibold text-base-content">
						Creator payout address
					</span>
					<input
						type="text"
						class="input input-bordered w-full bg-base-100 font-mono text-xs"
						bind:value={payoutAddress}
						placeholder="0x... (defaults to your wallet)"
					/>
				</label>

				<label class="block">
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
						0 to skip, or at least 0.0001 ETH (capped at 0.25% of supply).
					</span>
				</label>
			</div>

			<button
				type="button"
				class="btn btn-ghost btn-sm w-full border border-base-300 text-xs"
				onclick={resetToDefaults}
			>
				Reset to safe defaults
			</button>
		</div>
	{/if}
</div>