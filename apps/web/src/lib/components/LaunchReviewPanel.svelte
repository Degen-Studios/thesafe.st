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
				<label
					class="flex items-start gap-2 rounded-lg border border-warning/40 bg-warning/10 p-2.5 text-xs text-base-content/90"
					data-testid={`launch-review-ack-${i + 1}`}
				>
					<input
						type="checkbox"
						class="checkbox checkbox-warning checkbox-xs mt-0.5 shrink-0"
						bind:checked={acks[i]}
					/>
					<span>{statement}</span>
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
