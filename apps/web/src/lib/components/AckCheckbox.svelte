<!-- apps/web/src/lib/components/AckCheckbox.svelte -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	let {
		checked = $bindable(false),
		testid,
		children
	}: {
		checked?: boolean;
		testid?: string;
		children: Snippet;
	} = $props();
</script>

<!-- The native checkbox stays in the DOM (visually hidden) for keyboard,
     screen reader and form behavior; the square next to it is the visual.
     The whole row is a label, so clicking anywhere on it toggles the box. -->
<label
	class="flex cursor-pointer items-start gap-3 rounded-lg border p-2.5 text-xs transition-colors {checked
		? 'border-warning/70 bg-warning/15 text-base-content'
		: 'border-warning/40 bg-warning/10 text-base-content/90'}"
	data-testid={testid}
>
	<input type="checkbox" class="peer sr-only" bind:checked />
	<span
		aria-hidden="true"
		class="mt-px flex h-5 w-5 shrink-0 items-center justify-center rounded-[4px] border-2 transition-colors peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-primary {checked
			? 'border-warning bg-warning text-warning-content'
			: 'border-warning bg-base-100'}"
		data-testid={testid ? testid + '-box' : undefined}
		data-checked={checked ? 'true' : 'false'}
	>
		{#if checked}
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
	<span class="leading-5">{@render children()}</span>
</label>
