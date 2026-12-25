<!-- apps/web/src/lib/components/WhitepaperList.svelte -->
<script lang="ts">
	import type { ListItem } from '#lib/whitepaper/markdown.ts';
	import WhitepaperInline from './WhitepaperInline.svelte';
	import WhitepaperList from './WhitepaperList.svelte';

	let {
		items,
		ordered = false,
		depth = 0
	}: {
		items: ListItem[];
		ordered?: boolean;
		depth?: number;
	} = $props();

	let isTaskList = $derived(items.length > 0 && items.every((item) => item.kind === 'task'));
</script>

{#if isTaskList}
	<ul class="space-y-2.5 {depth > 0 ? 'mt-2 pl-4' : 'my-4'}">
		{#each items as item}
			<li class="flex items-start gap-2.5 text-sm leading-relaxed text-base-content/85 sm:text-[15px]">
				<span
					aria-label={item.checked ? 'Completed item' : 'Normative checklist item'}
					class="mt-1 inline-flex h-4 w-4 shrink-0 items-center justify-center rounded border font-mono text-[10px] {item.checked
						? 'border-primary bg-primary/20 text-primary'
						: 'border-primary/45 bg-base-200 text-primary/70'}"
				>
					{item.checked ? '✓' : ''}
				</span>
				<div class="min-w-0 flex-1">
					<WhitepaperInline tokens={item.text} />
					{#if item.children.length > 0}
						<WhitepaperList
							items={item.children}
							ordered={item.children[0].kind === 'ordered'}
							depth={depth + 1}
						/>
					{/if}
				</div>
			</li>
		{/each}
	</ul>
{:else if ordered}
	<ol
		class="list-decimal space-y-2.5 pl-5 text-sm leading-relaxed text-base-content/85 marker:font-mono marker:text-primary/80 sm:text-[15px] {depth > 0
			? 'mt-2'
			: 'my-4'}"
	>
		{#each items as item}
			<li class="pl-1">
				<WhitepaperInline tokens={item.text} />
				{#if item.children.length > 0}
					<WhitepaperList
						items={item.children}
						ordered={item.children[0].kind === 'ordered'}
						depth={depth + 1}
					/>
				{/if}
			</li>
		{/each}
	</ol>
{:else}
	<ul
		class="list-disc space-y-2.5 pl-5 text-sm leading-relaxed text-base-content/85 marker:text-primary/70 sm:text-[15px] {depth > 0
			? 'mt-2'
			: 'my-4'}"
	>
		{#each items as item}
			<li class="pl-1">
				<WhitepaperInline tokens={item.text} />
				{#if item.children.length > 0}
					<WhitepaperList
						items={item.children}
						ordered={item.children[0].kind === 'ordered'}
						depth={depth + 1}
					/>
				{/if}
			</li>
		{/each}
	</ul>
{/if}
