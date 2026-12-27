<!-- apps/web/src/lib/components/TradePresets.svelte -->
<script lang="ts">
	let {
		buttons,
		onPick,
		note = null
	}: {
		buttons: { label: string; testid: string; disabled?: boolean; title?: string }[];
		onPick: (testid: string) => void;
		note?: string | null;
	} = $props();
</script>

<div class="space-y-1">
	<div class="flex flex-wrap gap-1.5">
		{#each buttons as btn (btn.testid)}
			<button
				type="button"
				class="btn btn-xs border border-base-300 font-mono"
				data-testid={btn.testid}
				disabled={btn.disabled ?? false}
				title={btn.title}
				onclick={() => onPick(btn.testid)}
			>
				{btn.label}
			</button>
		{/each}
	</div>
	{#if note}
		<p class="text-[11px] leading-snug text-base-content/60">{note}</p>
	{/if}
</div>