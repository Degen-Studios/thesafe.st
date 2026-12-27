<!-- apps/web/src/lib/components/ChainIcon.svelte -->
<script lang="ts">
	import { chainIconSvg } from '#lib/protocol/chainIcons.ts';

	// Inline vector chain icon, crisp at any size. The SVG source is one of our
	// own constant strings from chainIcons.ts, never user input.
	let { chainId, class: className = 'h-4 w-4' }: { chainId: number; class?: string } = $props();

	let svgMarkup = $derived(
		chainIconSvg(chainId).replace(
			'<svg ',
			`<svg class="${className} block shrink-0 rounded-full" aria-hidden="true" `
		)
	);
</script>

{@html svgMarkup}