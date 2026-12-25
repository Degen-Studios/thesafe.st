<!-- apps/web/src/lib/components/WhitepaperInline.svelte -->
<script lang="ts">
	import type { InlineToken } from '#lib/whitepaper/markdown.ts';
	import WhitepaperInline from './WhitepaperInline.svelte';

	let { tokens }: { tokens: InlineToken[] } = $props();
</script>

{#each tokens as token}
	{#if token.kind === 'text'}
		{token.text}
	{:else if token.kind === 'bold'}
		<strong class="font-semibold text-base-content">
			<WhitepaperInline tokens={token.children} />
		</strong>
	{:else if token.kind === 'italic'}
		<em class="italic text-base-content/90">
			<WhitepaperInline tokens={token.children} />
		</em>
	{:else if token.kind === 'code'}
		<code class="rounded bg-base-300/80 px-1.5 py-0.5 font-mono text-[0.85em] text-secondary">
			{token.text}
		</code>
	{:else if token.kind === 'link'}
		{#if token.external}
			<a
				href={token.url}
				target="_blank"
				rel="noopener noreferrer"
				class="break-all text-secondary underline decoration-secondary/40 underline-offset-2 transition hover:text-primary hover:decoration-primary"
			>
				<WhitepaperInline tokens={token.text} />
			</a>
		{:else}
			<a
				href={token.url}
				class="text-primary underline decoration-primary/40 underline-offset-2 transition hover:decoration-primary"
			>
				<WhitepaperInline tokens={token.text} />
			</a>
		{/if}
	{:else if token.kind === 'xref'}
		{#if token.slug}
			<a
				href={`#${token.slug}`}
				class="inline-flex items-center rounded border border-primary/30 bg-primary/10 px-1.5 py-0.5 align-baseline font-mono text-[0.82em] font-medium text-primary transition hover:border-primary/60 hover:bg-primary/20"
				title={`Jump to section ${token.target}`}
			>
				{token.label}
			</a>
		{:else}
			<span class="font-mono text-[0.88em] text-base-content/85">{token.label}</span>
		{/if}
	{/if}
{/each}
