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
			<li>
				<button
					type="button"
					class="flex w-full cursor-pointer items-start gap-1.5 rounded text-left focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-warning"
	
					aria-expanded={openIndex === i}
					aria-controls={`tldr-detail-${uid}-${i}`}
					onclick={() => {
						openIndex = openIndex === i ? null : i;
					}}
				>
					<svg
						aria-hidden="true"
						viewBox="0 0 16 16"
						fill="none"
						stroke="currentColor"
						stroke-width="2"
						stroke-linecap="round"
						stroke-linejoin="round"
						class="tldr-chevron mt-0.5 h-3 w-3 shrink-0 text-warning {openIndex === i ? 'rotate-90' : ''}"
					>
						<path d="M6 3.5 10.5 8 6 12.5" />
					</svg>
					<span
						aria-hidden="true"
						class="mt-px inline-flex h-4 w-4 shrink-0 items-center justify-center rounded-full border border-warning/70 font-mono text-[9px] font-bold text-warning transition-colors hover:bg-warning/15"
					>
						!
					</span>
					<span class="min-w-0">{bullet.text}</span>
				</button>
				<span
					id={`tldr-detail-${uid}-${i}`}
					hidden={openIndex !== i}
					class="mt-0.5 block pl-[2.375rem] text-base-content/65"
				>
					{bullet.detail}
				</span>
			</li>
		{/each}
	</ul>
</section>

<style>
	.tldr-chevron {
		transition: transform 150ms ease;
	}

	@media (prefers-reduced-motion: reduce) {
		.tldr-chevron {
			transition: none;
		}
	}
</style>
