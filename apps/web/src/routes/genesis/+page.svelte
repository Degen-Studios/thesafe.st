<!-- apps/web/src/routes/genesis/+page.svelte -->
<script lang="ts">
	import WhitepaperInline from '#lib/components/WhitepaperInline.svelte';
	import WhitepaperList from '#lib/components/WhitepaperList.svelte';
	import { LAUNCH_PAUSE_BUTTON_TITLE, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';
	import { GENESIS_CHARTER_DOC } from '#lib/whitepaper/genesis.ts';
	import type { CellAlign } from '#lib/whitepaper/markdown.ts';

	const doc = GENESIS_CHARTER_DOC;

	function alignClass(align: CellAlign | undefined): string {
		if (align === 'center') return 'text-center';
		if (align === 'right') return 'text-right';
		return 'text-left';
	}
</script>

<svelte:head>
	<title>Genesis Token Charter (§7.6) | TheSafe.st</title>
	<meta
		name="description"
		content="TheSafe.st Genesis Platform Community Token Charter: eat-your-own-cooking invariants, strictly bounded TWAB governance scope, permanently non-governable protocol rules, and Base Mainnet launch parameters."
	/>
</svelte:head>

<div class="space-y-8" id="top">
	<!-- Hero Header -->
	<section
		class="rounded-2xl border border-base-300 bg-gradient-to-br from-base-200 via-base-200 to-base-300/60 p-6 sm:p-8"
		data-testid="genesis-hero"
	>
		<div class="flex flex-wrap items-center gap-2 font-mono text-[11px] sm:text-xs">
			<span class="badge badge-primary font-semibold">WHITEPAPER §7.6</span>
			<span class="badge badge-outline border-primary/40 text-primary">
				BASE MAINNET TOKEN #1
			</span>
			<span class="badge badge-outline border-base-content/25">ZERO PRE-MINT</span>
			<span class="badge badge-outline border-base-content/25">14-DAY TWAB GOVERNANCE</span>
			<a
				href="/audit"
				class="badge badge-warning badge-outline hover:bg-warning/15"
			>
				V1 OPEN BETA · EXTERNAL AUDIT PENDING
			</a>
		</div>

		<div class="mt-4 flex flex-col gap-5 lg:flex-row lg:items-start lg:justify-between">
			<div class="max-w-3xl space-y-2">
				<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-4xl">
					{doc.title}
				</h1>
				<p class="text-sm leading-relaxed text-base-content/75">
					TheSafe.st launches its own community governance token directly through the immutable,
					zero-admin <span class="font-mono text-base-content">TokenFactory</span> on Base Mainnet
					(<span class="font-mono text-base-content">8453</span>) under the exact same rules as every
					third-party launch.
				</p>
			</div>

			<div class="flex flex-wrap items-center gap-2.5 print:hidden">
				{#if !PLATFORM_TOKEN_DELISTED}
					<a
						href="/token/8453/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D"
						class="btn btn-primary btn-sm font-semibold"
					>
						$SAFEST on Base
					</a>
					<a
						href="/token/4663/0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D"
						class="btn btn-outline btn-sm border-primary/40 font-mono text-xs text-primary"
					>
						$SAFEST on Robinhood
					</a>
					<a
						href="/verify?chain=all&address=0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D"
						class="btn btn-outline btn-sm border-base-300 font-mono text-xs"
					>
						Cross-Chain Proof
					</a>
				{/if}
				<a
					href="/whitepaper#7-6-genesis-platform-community-token-added-2026-12-25"
					class="btn btn-outline btn-sm border-base-300 font-mono text-xs"
				>
					Whitepaper §7.6
				</a>
				<button
					type="button"
					class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
					onclick={() => window.print()}
				>
					Print / PDF
				</button>
			</div>
		</div>

		{#if PLATFORM_TOKEN_DELISTED}
			<div
				class="mt-5 rounded-xl border border-warning/40 bg-warning/10 px-4 py-3 text-xs leading-relaxed text-base-content/90"
				role="status"
				data-testid="genesis-delisted-banner"
			>
				<strong class="font-semibold text-warning">Delisted from website:</strong>
				$SAFEST has been removed from discovery pages and buying is disabled in the TheSafe.st
				interface while protocol upgrades are under review. Existing holders can still sell unlocked
				tokens directly back to the bonding curve.
			</div>
		{/if}

		<div
			class="mt-5 flex items-start gap-2.5 rounded-xl border border-primary/25 bg-primary/8 px-4 py-3 text-xs leading-relaxed text-base-content/85"
		>
			<span class="mt-0.5 inline-block h-2 w-2 shrink-0 rounded-full bg-primary"></span>
			<p>
				<strong class="font-semibold text-base-content">Immutability &amp; Compliance Boundary:</strong>
				Genesis TWAB governance controls additive ecosystem growth surfaces only and can never alter
				any launched token, bonding curve, sealed LP adapter, T1 treasury, or fee cap. The Genesis
				token is <strong class="text-primary">rug-resistant</strong> by verifiable on-chain design,
				never risk-free.
			</p>
		</div>
	</section>

	<!-- Two-Column Reader -->
	<div class="lg:grid lg:grid-cols-[260px_minmax(0,1fr)] lg:items-start lg:gap-8">
		<aside
			class="hidden lg:sticky lg:top-20 lg:block print:hidden"
			aria-label="Genesis Charter Articles"
			data-testid="genesis-toc"
		>
			<div class="rounded-2xl border border-base-300 bg-base-200/60 p-4">
				<div class="flex items-center justify-between">
					<h2 class="font-mono text-xs font-semibold uppercase tracking-wider text-primary">
						Articles
					</h2>
					<a href="#top" class="font-mono text-[11px] text-base-content/55 hover:text-primary">
						Top &uarr;
					</a>
				</div>
				<nav class="mt-3">
					<ul class="space-y-1 text-xs">
						{#each doc.toc as entry (entry.slug)}
							<li>
								<a
									href={`#${entry.slug}`}
									class="block rounded-lg px-2.5 py-1.5 font-medium text-base-content/75 transition hover:bg-base-300/60 hover:text-primary"
								>
									{entry.label}
								</a>
							</li>
						{/each}
					</ul>
				</nav>
			</div>
		</aside>

		<article
			class="min-w-0 rounded-2xl border border-base-300 bg-base-200/45 p-5 [overflow-wrap:anywhere] sm:p-8 lg:p-10"
			data-testid="genesis-article"
		>
			{#each doc.blocks as block, blockIndex}
				{#if block.kind === 'heading'}
					{#if block.level === 2}
						<h2
							id={block.slug}
							class="scroll-mt-24 text-xl font-bold tracking-tight text-base-content sm:text-2xl {blockIndex === 0
								? ''
								: 'mt-10 border-t border-base-300/80 pt-7'}"
						>
							<WhitepaperInline tokens={block.text} />
						</h2>
					{:else}
						<h3 id={block.slug} class="mt-6 scroll-mt-24 text-base font-semibold text-base-content sm:text-lg">
							<WhitepaperInline tokens={block.text} />
						</h3>
					{/if}
				{:else if block.kind === 'paragraph'}
					<p class="my-3.5 text-sm leading-7 text-base-content/85 sm:text-[15px]">
						<WhitepaperInline tokens={block.text} />
					</p>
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
												)}"
											>
												<WhitepaperInline tokens={cell} />
											</td>
										{/each}
									</tr>
								{/each}
							</tbody>
						</table>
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
				<span>TheSafe.st Genesis Token Charter · Canonical Governance Specification</span>
				<div class="flex items-center gap-3 font-mono">
					<a href="/whitepaper" class="text-primary hover:underline">Whitepaper</a>
					<span class="text-base-content/30">|</span>
					<a href="/audit" class="text-primary hover:underline">Audit</a>
					<span class="text-base-content/30">|</span>
					<a href="/verify" class="text-primary hover:underline">Verify</a>
					<span class="text-base-content/30">|</span>
					{#if LAUNCHES_PAUSED}
						<span
							class="cursor-not-allowed text-base-content/40"
							title={LAUNCH_PAUSE_BUTTON_TITLE}
						>
							Launch &rarr;
						</span>
					{:else}
						<a href="/launch" class="text-primary hover:underline">Launch &rarr;</a>
					{/if}
				</div>
			</div>
		</article>
	</div>
</div>
