<!-- apps/web/src/lib/components/LaunchReviewPanel.svelte -->
<script lang="ts">
	import { canLaunch } from '#lib/protocol/disclosures.ts';

	let {
		lines,
		acknowledged = $bindable(false),
		submitting,
		onConfirm,
		onBack
	}: {
		lines: string[];
		acknowledged?: boolean;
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

		<label
			class="flex items-start gap-2 rounded-lg border border-warning/40 bg-warning/10 p-2.5 text-xs text-base-content/90"
			data-testid="launch-review-ack"
		>
			<input
				type="checkbox"
				class="checkbox checkbox-warning checkbox-xs mt-0.5 shrink-0"
				bind:checked={acknowledged}
			/>
			<span>I've read and understand these rules, and they can never be changed.</span>
		</label>

		<div class="flex flex-wrap gap-2">
			<button
				type="button"
				class="btn btn-primary flex-1 font-semibold"
				disabled={!canLaunch(true, acknowledged) || submitting}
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
