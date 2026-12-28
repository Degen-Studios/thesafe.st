<!-- apps/web/src/routes/whitepaper/+page.svelte -->
<script lang="ts">
	import { onMount } from 'svelte';

	import WhitepaperInline from '#lib/components/WhitepaperInline.svelte';
	import WhitepaperList from '#lib/components/WhitepaperList.svelte';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';
	import { LAUNCH_PAUSE_BUTTON_TITLE, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';
	import { WHITEPAPER_DOC } from '#lib/whitepaper/content.ts';
	import type { BlockNode, CellAlign, InlineToken } from '#lib/whitepaper/markdown.ts';

	const doc = WHITEPAPER_DOC;
	const majorSectionCount = doc.toc.filter((entry) => entry.level === 2 && entry.sectionKey).length;

	let tocFilter = $state('');
	let activeSlug = $state(doc.toc[0]?.slug ?? '');
	let copiedSlug = $state<string | null>(null);
	let copiedCodeIndex = $state<number | null>(null);
	let mobileTocOpen = $state(false);

	let filteredToc = $derived.by(() => {
		const query = tocFilter.trim().toLowerCase();
		if (!query) return doc.toc;
		return doc.toc.filter(
			(entry) =>
				entry.label.toLowerCase().includes(query) ||
				(entry.sectionKey && `§${entry.sectionKey}`.includes(query))
		);
	});

	onMount(() => {
		const headingEls = Array.from(
			document.querySelectorAll<HTMLElement>('[data-wp-heading="true"]')
		);
		if (headingEls.length === 0) return;

		if (window.location.hash) {
			const hashSlug = window.location.hash.slice(1);
			if (doc.toc.some((entry) => entry.slug === hashSlug)) {
				activeSlug = hashSlug;
			}
		}

		const observer = new IntersectionObserver(
			(entries) => {
				const visible = entries
					.filter((entry) => entry.isIntersecting)
					.sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
				if (visible.length > 0) {
					activeSlug = visible[0].target.id;
				}
			},
			{
				rootMargin: '-96px 0px -70% 0px',
				threshold: 0
			}
		);

		for (const el of headingEls) {
			observer.observe(el);
		}

		return () => observer.disconnect();
	});

	async function copyAnchorLink(slug: string) {
		try {
			const url = `${window.location.origin}${window.location.pathname}#${slug}`;
			await navigator.clipboard.writeText(url);
			window.history.replaceState(null, '', `#${slug}`);
			copiedSlug = slug;
			setTimeout(() => {
				if (copiedSlug === slug) copiedSlug = null;
			}, 1800);
		} catch {
			window.location.hash = slug;
		}
	}

	async function copyCodeBlock(code: string, index: number) {
		try {
			await navigator.clipboard.writeText(code);
			copiedCodeIndex = index;
			setTimeout(() => {
				if (copiedCodeIndex === index) copiedCodeIndex = null;
			}, 1800);
		} catch {
			// Clipboard unavailable in restricted context
		}
	}

	function alignClass(align: CellAlign | undefined): string {
		if (align === 'center') return 'text-center';
		if (align === 'right') return 'text-right';
		return 'text-left';
	}

	function isCompactKeyHeader(headerTokens: InlineToken[] | undefined): boolean {
		if (!headerTokens) return false;
		const text = headerTokens
			.map((t) => (t.kind === 'text' || t.kind === 'code' ? t.text : ''))
			.join('')
			.trim()
			.toLowerCase();
		return ['id', 'date', 'field', 'pool type', 'dex shape', 'rule'].includes(text);
	}

	function isMetaCalloutParagraph(block: BlockNode): boolean {
		if (block.kind !== 'paragraph' || block.text.length === 0) return false;
		const first = block.text[0];
		if (first.kind !== 'bold') return false;
		const lead = first.children
			.map((t) => (t.kind === 'text' ? t.text : ''))
			.join('')
			.trim();
		return (
			lead.startsWith('Never claim') ||
			lead.startsWith('Buys are NEVER') ||
			lead.startsWith('Always choose') ||
			lead.startsWith('Allowed value surface')
		);
	}
</script>

<svelte:head>
	<title>Whitepaper | TheSafe.st SafeSuperToken Protocol</title>
	<meta
		name="description"
		content="Read the standalone SafeSuperToken Whitepaper: immutable rug-resistant liquidity adapters, per-chain whale wall, lockup mechanics, keyless Fee Disbursement Contract, autonomous treasury, and multi-chain eligibility."
	/>
	<meta property="og:type" content="article" />
	<meta property="og:site_name" content="TheSafe.st" />
	<meta property="og:title" content="TheSafe.st: SafeSuperToken Whitepaper" />
	<meta
		property="og:description"
		content="Consolidated architecture and safety specification for the SafeSuperToken zero-admin, rug-resistant token launch protocol across Base, Robinhood Chain, and Solana."
	/>
	<meta property="og:url" content="https://thesafe.st/whitepaper" />
	<meta property="og:image" content="https://thesafe.st/og-image.png" />
	<meta name="twitter:card" content="summary_large_image" />
	<meta name="twitter:title" content="TheSafe.st: SafeSuperToken Whitepaper" />
	<meta
		name="twitter:description"
		content="Consolidated architecture and safety specification for the SafeSuperToken zero-admin, rug-resistant token launch protocol."
	/>
	<meta name="twitter:image" content="https://thesafe.st/og-image.png" />
</svelte:head>

<div class="space-y-8" id="top">
	<!-- Hero & Document Control Header -->
	<section
		class="rounded-2xl border border-base-300 bg-base-200/70 p-6 shadow-sm sm:p-8"
		data-testid="whitepaper-hero"
	>
		<div class="flex flex-wrap items-center gap-2 font-mono text-[11px] sm:text-xs">
			<span class="badge badge-primary badge-outline">SAFESUPERTOKEN SPECIFICATION</span>
			<span class="badge border border-base-content/25 bg-base-100/60 text-base-content/85">
				ZERO-ADMIN · NO MULTISIG
			</span>
			<span class="badge badge-secondary badge-outline">BASE · ROBINHOOD CHAIN · SOLANA</span>
			<span class="badge border border-base-300 bg-base-100/50 text-base-content/75">
				REVISED 2026-12-28 (V1.1)
			</span>
		</div>

		<div class="mt-4 flex flex-col gap-5 lg:flex-row lg:items-start lg:justify-between">
			<div class="max-w-3xl space-y-2.5">
				<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-4xl">
					{doc.title}
				</h1>
				{#if doc.subtitle}
					<p class="text-sm font-medium text-primary sm:text-base">{doc.subtitle}</p>
				{/if}
				<div class="flex flex-wrap items-center gap-3 pt-1 font-mono text-xs text-base-content/65">
					<span>{majorSectionCount} sections (§1 to §{majorSectionCount})</span>
					<span class="text-base-content/30">·</span>
					<span>{doc.wordCount.toLocaleString('en-US')} words</span>
					<span class="text-base-content/30">·</span>
					<span>~{doc.readingMinutes} min read</span>
				</div>
			</div>

			<div class="flex flex-wrap items-center gap-2.5 print:hidden">
				{#if LAUNCHES_PAUSED}
					<button
						type="button"
						class="btn btn-primary btn-sm font-semibold"
						disabled
						title={LAUNCH_PAUSE_BUTTON_TITLE}
						data-testid="whitepaper-launch-btn"
					>
						Launch Token
					</button>
				{:else}
					<a href="/launch" class="btn btn-primary btn-sm font-semibold">Launch Token</a>
				{/if}
				<a href="/audit" class="btn btn-outline btn-sm border-primary/40 text-primary">
					Security Review
				</a>
				{#if !PLATFORM_TOKEN_DELISTED}
					<a href="/genesis" class="btn btn-outline btn-sm border-base-300">
						Genesis Charter
					</a>
				{/if}
				<a href="/" class="btn btn-outline btn-sm border-base-300">Explore Launches</a>
				<button
					type="button"
					class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
					onclick={() => window.print()}
				>
					Print / PDF
				</button>
			</div>
		</div>

		{#if doc.meta.length > 0}
			<dl class="mt-6 grid gap-3 border-t border-base-300/80 pt-5 sm:grid-cols-2">
				{#each doc.meta as field}
					<div class="min-w-0 rounded-xl border border-base-300/70 bg-base-100/60 p-3.5 text-xs leading-relaxed [overflow-wrap:anywhere]">
						<dt class="font-mono text-[11px] font-semibold uppercase tracking-wider text-primary">
							{field.key}
						</dt>
						<dd class="mt-1 text-base-content/80">
							<WhitepaperInline tokens={field.value} />
						</dd>
					</div>
				{/each}
			</dl>
		{/if}

		<div
			class="mt-5 flex items-start gap-2.5 rounded-xl border border-primary/25 bg-primary/8 px-4 py-3 text-xs leading-relaxed text-base-content/85"
		>
			<span class="mt-0.5 inline-block h-2 w-2 shrink-0 rounded-full bg-primary"></span>
			<p>
				<strong class="font-semibold text-base-content">Compliance disclosure (§1.1, §9.3):</strong>
				SafeSuperToken launches are designed to be <strong class="text-primary">rug-resistant</strong>
				through verifiable on-chain invariants, and are <strong>never risk-free</strong>. Market risk,
				smart-contract risk, and infrastructure risk always remain.
			</p>
		</div>
	</section>

	<!-- Mobile Collapsible Table of Contents -->
	<details
		bind:open={mobileTocOpen}
		class="rounded-2xl border border-base-300 bg-base-200/60 p-4 lg:hidden print:hidden"
		data-testid="whitepaper-mobile-toc"
	>
		<summary class="flex cursor-pointer list-none items-center justify-between font-semibold text-sm">
			<span class="flex items-center gap-2">
				<span class="font-mono text-xs text-primary">TOC</span>
				<span>Table of Contents ({doc.toc.length} headings)</span>
			</span>
			<span class="font-mono text-xs text-base-content/60">{mobileTocOpen ? 'Hide' : 'Show'}</span>
		</summary>
		<nav aria-label="Whitepaper sections (mobile)" class="mt-3 max-h-72 overflow-y-auto border-t border-base-300/70 pt-3">
			<ul class="space-y-1 text-xs">
				{#each doc.toc as entry}
					<li>
						<a
							href={`#${entry.slug}`}
							onclick={() => (mobileTocOpen = false)}
							class="block rounded-lg px-2.5 py-1.5 transition {entry.level === 3
								? 'pl-5 text-base-content/70'
								: 'font-medium text-base-content/90'} {activeSlug === entry.slug
								? 'bg-primary/15 text-primary'
								: 'hover:bg-base-300/70'}"
						>
							{entry.label}
						</a>
					</li>
				{/each}
			</ul>
		</nav>
	</details>

	<!-- Two-Column Reader: Sticky Sidebar TOC + Full Document Body -->
	<div class="lg:grid lg:grid-cols-[270px_minmax(0,1fr)] lg:items-start lg:gap-8">
		<aside
			class="hidden lg:sticky lg:top-20 lg:block lg:max-h-[calc(100vh-6rem)] lg:overflow-y-auto print:hidden"
			aria-label="Whitepaper Table of Contents"
			data-testid="whitepaper-toc"
		>
			<div class="rounded-2xl border border-base-300 bg-base-200/60 p-4">
				<div class="flex items-center justify-between">
					<h2 class="font-mono text-xs font-semibold uppercase tracking-wider text-primary">
						Contents
					</h2>
					<a href="#top" class="font-mono text-[11px] text-base-content/55 hover:text-primary">
						Top ↑
					</a>
				</div>

				<div class="mt-3">
					<input
						type="search"
						bind:value={tocFilter}
						aria-label="Filter whitepaper sections"
						placeholder="Filter sections (e.g. §4, Solana)..."
						class="input input-xs w-full border-base-300 bg-base-100 text-xs placeholder:text-base-content/45"
					/>
				</div>

				<nav class="mt-3">
					{#if filteredToc.length === 0}
						<p class="px-2 py-3 text-xs text-base-content/55">No matching sections.</p>
					{:else}
						<ul class="space-y-0.5 text-xs">
							{#each filteredToc as entry}
								<li>
									<a
										href={`#${entry.slug}`}
										class="block rounded-lg border-l-2 py-1.5 pr-2 transition {entry.level === 3
											? 'pl-4 text-[11px]'
											: 'pl-2.5 font-medium'} {activeSlug === entry.slug
											? 'border-primary bg-primary/12 text-primary'
											: 'border-transparent text-base-content/75 hover:border-base-300 hover:bg-base-300/50 hover:text-base-content'}"
									>
										{entry.label}
									</a>
								</li>
							{/each}
						</ul>
					{/if}
				</nav>
			</div>
		</aside>

		<article
			class="min-w-0 rounded-2xl border border-base-300 bg-base-200/45 p-5 [overflow-wrap:anywhere] sm:p-8 lg:p-10"
			data-testid="whitepaper-article"
		>
			{#each doc.blocks as block, blockIndex}
				{#if block.kind === 'heading'}
					{#if block.level === 2}
						<div
							id={block.slug}
							data-wp-heading="true"
							class="group scroll-mt-24 {blockIndex === 0
								? ''
								: 'mt-12 border-t border-base-300/85 pt-8'}"
						>
							<div class="flex flex-wrap items-center justify-between gap-2">
								<h2 class="flex flex-wrap items-center gap-2.5 text-xl font-bold tracking-tight text-base-content sm:text-2xl">
									{#if block.sectionKey}
										<span
											class="inline-flex items-center rounded-md border border-primary/35 bg-primary/12 px-2 py-0.5 font-mono text-xs font-semibold text-primary"
										>
											§{block.sectionKey}
										</span>
									{/if}
									<span><WhitepaperInline tokens={block.text} /></span>
								</h2>
								<button
									type="button"
									onclick={() => copyAnchorLink(block.slug)}
									class="rounded px-2 py-0.5 font-mono text-xs text-base-content/45 opacity-80 transition hover:bg-base-300 hover:text-primary sm:opacity-0 sm:group-hover:opacity-100 sm:focus:opacity-100 print:hidden"
									aria-label={`Copy link to ${block.plainText}`}
									title="Copy section link"
								>
									{copiedSlug === block.slug ? 'Copied' : '#'}
								</button>
							</div>
						</div>
					{:else if block.level === 3}
						<div id={block.slug} data-wp-heading="true" class="group mt-8 scroll-mt-24">
							<div class="flex items-start justify-between gap-2">
								<h3 class="text-base font-semibold tracking-tight text-base-content sm:text-lg">
									<WhitepaperInline tokens={block.text} />
								</h3>
								<button
									type="button"
									onclick={() => copyAnchorLink(block.slug)}
									class="shrink-0 rounded px-1.5 py-0.5 font-mono text-xs text-base-content/45 opacity-80 transition hover:bg-base-300 hover:text-primary sm:opacity-0 sm:group-hover:opacity-100 sm:focus:opacity-100 print:hidden"
									aria-label={`Copy link to ${block.plainText}`}
									title="Copy section link"
								>
									{copiedSlug === block.slug ? 'Copied' : '#'}
								</button>
							</div>
						</div>
					{:else}
						<h4
							id={block.slug}
							class="mt-6 scroll-mt-24 font-mono text-xs font-semibold uppercase tracking-wider text-secondary sm:text-sm"
						>
							<WhitepaperInline tokens={block.text} />
						</h4>
					{/if}
				{:else if block.kind === 'paragraph'}
					{#if isMetaCalloutParagraph(block)}
						<div
							class="my-4 rounded-xl border border-primary/30 bg-primary/8 px-4 py-3 text-sm leading-relaxed text-base-content/90 sm:text-[15px]"
						>
							<WhitepaperInline tokens={block.text} />
						</div>
					{:else}
						<p class="my-3.5 text-sm leading-7 text-base-content/85 sm:text-[15px]">
							<WhitepaperInline tokens={block.text} />
						</p>
					{/if}
				{:else if block.kind === 'list'}
					<WhitepaperList items={block.items} ordered={block.ordered} />
				{:else if block.kind === 'table'}
					<div class="my-5 overflow-x-auto rounded-xl border border-base-300 bg-base-100/65">
						<table class="w-full min-w-[420px] border-collapse text-left text-xs sm:text-sm">
							<thead>
								<tr class="border-b border-base-300 bg-base-300/60">
									{#each block.header as cell, colIdx}
										<th
											scope="col"
											class="px-3.5 py-2.5 font-mono text-[11px] font-semibold uppercase tracking-wider text-primary sm:text-xs {alignClass(
												block.align[colIdx]
											)}"
										>
											<WhitepaperInline tokens={cell} />
										</th>
									{/each}
								</tr>
							</thead>
							<tbody class="divide-y divide-base-300/60">
								{#each block.rows as row, rowIdx}
									<tr class={rowIdx % 2 === 1 ? 'bg-base-200/35' : ''}>
										{#each row as cell, colIdx}
											<td
												class="px-3.5 py-2.5 align-top leading-relaxed text-base-content/85 {alignClass(
													block.align[colIdx]
												)} {colIdx === 0 && isCompactKeyHeader(block.header[0])
													? 'whitespace-nowrap font-mono text-xs text-base-content'
													: ''}"
											>
												<WhitepaperInline tokens={cell} />
											</td>
										{/each}
									</tr>
								{/each}
							</tbody>
						</table>
					</div>
				{:else if block.kind === 'code'}
					<div class="my-5 overflow-hidden rounded-xl border border-base-300 bg-base-100/90">
						<div class="flex items-center justify-between border-b border-base-300 bg-base-300/50 px-3.5 py-2">
							<span class="font-mono text-[11px] font-semibold uppercase tracking-wider text-secondary">
								{block.lang ?? 'code'}
							</span>
							<button
								type="button"
								onclick={() => copyCodeBlock(block.code, blockIndex)}
								class="btn btn-ghost btn-xs h-6 min-h-0 px-2 font-mono text-[11px] text-base-content/75 hover:text-primary print:hidden"
							>
								{copiedCodeIndex === blockIndex ? 'Copied' : 'Copy'}
							</button>
						</div>
						<pre class="overflow-x-auto p-4 font-mono text-xs leading-relaxed text-base-content/90 sm:text-[13px]"><code>{block.code}</code></pre>
					</div>
				{:else if block.kind === 'quote'}
					<blockquote class="my-4 rounded-r-xl border-l-4 border-primary/60 bg-base-100/60 px-4 py-3 text-sm text-base-content/85">
						{#each block.blocks as inner}
							{#if inner.kind === 'paragraph'}
								<p class="leading-relaxed">
									<WhitepaperInline tokens={inner.text} />
								</p>
							{/if}
						{/each}
					</blockquote>
				{:else if block.kind === 'hr'}
					<hr class="my-8 border-base-300" />
				{/if}
			{/each}

			<div
				class="mt-10 flex flex-wrap items-center justify-between gap-3 border-t border-base-300/80 pt-6 text-xs text-base-content/65 print:hidden"
			>
				<span>TheSafe.st SafeSuperToken Whitepaper · Standalone protocol reference</span>
				<div class="flex items-center gap-3">
					<a href="#top" class="font-mono text-primary hover:underline">Back to top ↑</a>
					<span class="text-base-content/30">|</span>
					<a href="/audit" class="font-mono text-primary hover:underline">Audit Package</a>
					<span class="text-base-content/30">|</span>
					{#if LAUNCHES_PAUSED}
						<span
							class="cursor-not-allowed font-mono text-base-content/40"
							title={LAUNCH_PAUSE_BUTTON_TITLE}
						>
							Launch Token &rarr;
						</span>
					{:else}
						<a href="/launch" class="font-mono text-primary hover:underline">Launch Token &rarr;</a>
					{/if}
				</div>
			</div>
		</article>
	</div>
</div>
