<!-- apps/web/src/lib/components/TldrPanel.svelte -->
<script lang="ts">
	import { TLDR_TITLE, tldrBullets } from '#lib/protocol/disclosures.ts';

	let {
		lockupDays = null,
		compact = false
	}: {
		lockupDays?: number | null;
		compact?: boolean;
	} = $props();

	// Short labels for each bullet's disclosure button, kept in bullet order.
	const SHORT_LABELS = [
		'lockup period',
		'gradual unlock',
		'same-day timer',
		'buying never stops',
		'wallet caps',
		'price impact cap',
		'immutable fees',
		'sealed liquidity',
		'real risk'
	] as const;

	let openIndex = $state<number | null>(null);
	// Unique per instance so ids stay unique when two panels share a page.
	const uid = $props.id();
	let bullets = $derived(tldrBullets(lockupDays ?? null));
</script>

<section
	class={compact
		? 'rounded-lg border border-base-300 bg-base-200/60 p-2.5 text-[11px] leading-snug'
		: 'rounded-xl border border-base-300 bg-base-200 p-4 text-xs sm:text-sm'}
	data-testid="tldr-panel"
>
	<h2
		class={compact
			? 'text-[11px] font-semibold text-base-content'
			: 'text-sm font-semibold text-base-content'}
	>
		{TLDR_TITLE}
	</h2>
	<ul class={compact ? 'mt-1.5 space-y-1 text-base-content/80' : 'mt-2 space-y-1.5 text-base-content/80'}>
		{#each bullets as bullet, i (i)}
			<li class="flex items-start gap-1.5">
				<span aria-hidden="true" class="select-none">&bull;</span>
				<button
					type="button"
					class="mt-px inline-flex cursor-pointer h-4 w-4 shrink-0 items-center justify-center rounded-full border border-primary/50 font-mono text-[9px] font-bold text-primary focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-primary"
					aria-label="More about: {SHORT_LABELS[i] ?? `point ${i + 1}`}"
					aria-expanded={openIndex === i}
					aria-controls={`tldr-detail-${uid}-${i}`}
					aria-describedby={`tldr-detail-${uid}-${i}`}
					onclick={() => {
						openIndex = openIndex === i ? null : i;
					}}
				>
					!
				</button>
				<span class="min-w-0">
					{bullet.text}
					<span
						id={`tldr-detail-${uid}-${i}`}
						hidden={openIndex !== i}
						class="mt-0.5 block text-base-content/65"
					>
						{bullet.detail}
					</span>
				</span>
			</li>
		{/each}
	</ul>
</section>