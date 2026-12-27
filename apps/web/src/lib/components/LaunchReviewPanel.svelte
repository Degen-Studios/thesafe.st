<!-- apps/web/src/lib/components/LaunchReviewPanel.svelte -->
<script lang="ts">
	import { canLaunch, LAUNCH_ACK_STATEMENTS } from '#lib/protocol/disclosures.ts';
	import TldrPanel from '#lib/components/TldrPanel.svelte';

	let {
		lines,
		lockupDays = null,
		chainId = null,
		acks = $bindable([false, false, false]),
		submitting,
		onConfirm,
		onBack
	}: {
		lines: string[];
		lockupDays?: number | null;
		chainId?: number | null;
		acks?: boolean[];
		submitting: boolean;
		onConfirm: () => void;
		onBack: () => void;
	} = $props();
</script>


	<div
		class="space-y-3 rounded-xl border border-primary/45 bg-base-100 p-4"
		data-testid="launch-review"
	>
		<h2 class="text-sm font-semibold text-base-content">
			Review Your Permanent Launch Choices
		</h2>
		<ul class="space-y-1.5 text-xs leading-relaxed text-base-content/80">
			{#each lines as line (line)}
				<li>{line}</li>
			{/each}
		</ul>

		<!-- Same shared TLDR as every other page, so the review matches the rules shown elsewhere. -->
		<TldrPanel compact {lockupDays} {chainId} />

		<div class="space-y-2">
			{#each LAUNCH_ACK_STATEMENTS as statement, i (i)}
				<!-- The native checkbox stays in the DOM (visually hidden) for keyboard,
				     screen reader and form behavior; the square next to it is the visual. -->
				<label
					class="flex cursor-pointer items-start gap-3 rounded-lg border p-2.5 text-xs transition-colors {acks[i]
						? 'border-warning/70 bg-warning/15 text-base-content'
						: 'border-warning/40 bg-warning/10 text-base-content/90'}"
					data-testid={`launch-review-ack-${i + 1}`}
				>
					<input type="checkbox" class="peer sr-only" bind:checked={acks[i]} />
					<span
						aria-hidden="true"
						class="mt-px flex h-5 w-5 shrink-0 items-center justify-center rounded-[4px] border-2 transition-colors peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-primary {acks[i]
							? 'border-warning bg-warning text-warning-content'
							: 'border-warning bg-base-100'}"
						data-testid={`launch-review-ack-${i + 1}-box`}
						data-checked={acks[i] ? 'true' : 'false'}
					>
						{#if acks[i]}
							<svg
								viewBox="0 0 16 16"
								class="h-3.5 w-3.5"
								fill="none"
								stroke="currentColor"
								stroke-width="2.75"
								stroke-linecap="round"
								stroke-linejoin="round"
							>
								<path d="M3.5 8.5 6.5 11.5 12.5 4.5" />
							</svg>
						{/if}
					</span>
					<span class="leading-5">{statement}</span>
				</label>
			{/each}
			<a href="/whitepaper" class="text-xs text-primary hover:underline">Read the full rules</a>
		</div>

		<div class="flex flex-wrap gap-2">
			<button
				type="button"
				class="btn btn-primary flex-1 font-semibold"
				disabled={!canLaunch(true, acks) || submitting}
				onclick={onConfirm}
			>
				{#if submitting}
					Simulating & Deploying 7-Contract Suite...
				{:else}
					Confirm and sign in wallet
				{/if}
			</button>
			<button
				type="button"
				class="btn btn-ghost border border-base-300"
				disabled={submitting}
				onclick={onBack}
			>
				Back to edit
			</button>
		</div>
	</div>
