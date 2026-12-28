<!-- apps/web/src/routes/audit/+page.svelte -->
<script lang="ts">
	import WhitepaperInline from '#lib/components/WhitepaperInline.svelte';
	import WhitepaperList from '#lib/components/WhitepaperList.svelte';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';
	import { AUDIT_BUNDLE_META, AUDIT_SCOPE_DOC } from '#lib/whitepaper/audit.ts';
	import { formatBundleKilobytes } from '#lib/whitepaper/auditMeta.ts';
	import type { CellAlign } from '#lib/whitepaper/markdown.ts';

	const doc = AUDIT_SCOPE_DOC;
	const meta = AUDIT_BUNDLE_META;

	const verifyCommand = `curl -fsSLO https://thesafe.st${meta.downloadPath} && echo "${meta.sha256}  ${meta.filename}" | sha256sum -c -`;

	let copiedKey = $state<string | null>(null);
	let mobileTocOpen = $state(false);

	async function copyText(key: string, value: string) {
		try {
			await navigator.clipboard.writeText(value);
			copiedKey = key;
			setTimeout(() => {
				if (copiedKey === key) copiedKey = null;
			}, 1800);
		} catch {
			// Clipboard unavailable in restricted browser context.
		}
	}

	function alignClass(align: CellAlign | undefined): string {
		if (align === 'center') return 'text-center';
		if (align === 'right') return 'text-right';
		return 'text-left';
	}
</script>

<svelte:head>
	<title>Open Security Review &amp; Audit Scope ({meta.freezeTag}) | TheSafe.st</title>
	<meta
		name="description"
		content="Open security review package for TheSafe.st SafeSuperToken v1 (v1.0.0-rc1): download the privacy-scrubbed audit tarball with SHA-256 checksum, inspect all 16 contracts, 7 libraries, 5 pre-audit fixes, and Foundry reproduction steps."
	/>
	<meta property="og:type" content="article" />
	<meta property="og:site_name" content="TheSafe.st" />
	<meta
		property="og:title"
		content="TheSafe.st Open Security Review Package ({meta.freezeTag})"
	/>
	<meta
		property="og:description"
		content="Self-audited, open for independent security review. Download the frozen v1.0.0-rc1 contracts, Foundry reports, and SHA-256 manifest."
	/>
	<meta property="og:url" content="https://thesafe.st/audit" />
	<meta property="og:image" content="https://thesafe.st/og-image.png" />
	<meta name="twitter:card" content="summary_large_image" />
	<meta name="twitter:image" content="https://thesafe.st/og-image.png" />
</svelte:head>

<div class="space-y-8" id="top">
	<!-- Hero & Open Review Status -->
	<section
		class="rounded-2xl border border-base-300 bg-gradient-to-br from-base-200 via-base-200 to-base-300/60 p-5 sm:p-8"
		data-testid="audit-hero"
	>
		<div class="flex flex-wrap items-center gap-2 font-mono text-[11px] sm:text-xs">
			<span class="badge badge-primary h-auto py-1 font-semibold">OPEN SECURITY REVIEW</span>
			<span class="badge badge-warning badge-outline h-auto whitespace-normal py-1 font-semibold leading-tight">
				V1 OPEN BETA · SELF-AUDITED · EXTERNAL AUDIT PENDING
			</span>
			<span class="badge badge-outline h-auto border-primary/40 py-1 text-primary">
				FREEZE {meta.freezeTag} ({meta.shortCommit})
			</span>
			<span class="badge badge-outline h-auto border-base-content/25 py-1">
				PRIVACY-SCRUBBED PUBLIC BUNDLE
			</span>
		</div>

		<div class="mt-4 flex flex-col gap-5 lg:flex-row lg:items-start lg:justify-between">
			<div class="max-w-3xl space-y-2.5">
				<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-4xl">
					{doc.title}
				</h1>
				<p class="text-sm leading-relaxed text-base-content/75">
					Every immutable contract in <span class="font-mono text-base-content">SafeSuperToken v1</span>
					is frozen at tag <span class="font-mono text-primary">{meta.freezeTag}</span> and published
					openly for independent security researchers, builders, and prospective auditors. No paid
					external third-party firm has signed off yet; verify the bytecode, tests, and invariants
					directly from the self-contained archive below.
				</p>
			</div>

			<div class="flex flex-wrap items-center gap-2.5 print:hidden">
				<a
					href={meta.downloadPath}
					download={meta.filename}
					class="btn btn-primary btn-sm font-semibold"
					data-testid="audit-download-cta"
				>
					Download Bundle ({formatBundleKilobytes(meta.bytes)})
				</a>
				<a
					href={meta.repoUrl}
					target="_blank"
					rel="noreferrer"
					class="btn btn-outline btn-sm border-base-300 font-mono text-xs"
				>
					GitHub Repo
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

		<!-- Quick Scope Metrics -->
		<div class="mt-6 grid gap-3 sm:grid-cols-2 lg:grid-cols-5">
			<div class="min-w-0 rounded-xl border border-base-300 bg-base-100/70 p-3.5">
				<div class="font-mono text-[11px] uppercase tracking-wider text-base-content/60">
					In-Scope Contracts
				</div>
				<div class="mt-1 font-mono text-lg font-bold text-primary">
					{meta.scopeStats.contracts} + {meta.scopeStats.libraries} libs
				</div>
				<div class="mt-0.5 text-[11px] text-base-content/65">All under EIP-170 cap</div>
			</div>
			<div class="min-w-0 rounded-xl border border-base-300 bg-base-100/70 p-3.5">
				<div class="font-mono text-[11px] uppercase tracking-wider text-base-content/60">
					Foundry Suite
				</div>
				<div class="mt-1 font-mono text-lg font-bold text-base-content">
					{meta.scopeStats.tests} tests
				</div>
				<div class="mt-0.5 text-[11px] text-base-content/65">
					{meta.scopeStats.invariants} stateful invariants
				</div>
			</div>
			<div class="min-w-0 rounded-xl border border-base-300 bg-base-100/70 p-3.5">
				<div class="font-mono text-[11px] uppercase tracking-wider text-base-content/60">
					Pre-Audit Fixes
				</div>
				<div class="mt-1 font-mono text-lg font-bold text-primary">
					{meta.scopeStats.preAuditFixes} remediated
				</div>
				<div class="mt-0.5 text-[11px] text-base-content/65">F-01 through F-05 locked</div>
			</div>
			<div class="min-w-0 rounded-xl border border-base-300 bg-base-100/70 p-3.5">
				<div class="font-mono text-[11px] uppercase tracking-wider text-base-content/60">
					Freeze Commit
				</div>
				<div class="mt-1 font-mono text-lg font-bold text-base-content">{meta.shortCommit}</div>
				<div class="mt-0.5 text-[11px] text-base-content/65">Zero contract drift</div>
			</div>
			<div class="min-w-0 rounded-xl border border-base-300 bg-base-100/70 p-3.5">
				<div class="font-mono text-[11px] uppercase tracking-wider text-base-content/60">
					External Sign-Off
				</div>
				<div class="mt-1 font-mono text-lg font-bold text-warning">Open Review</div>
				<div class="mt-0.5 text-[11px] text-base-content/65">Community &amp; firm ready</div>
			</div>
		</div>

		<!-- Download & Integrity Verification Box -->
		<div
			class="mt-6 rounded-xl border border-primary/30 bg-base-100/80 p-4 sm:p-5"
			data-testid="audit-download-card"
		>
			<div class="flex flex-wrap items-center justify-between gap-2">
				<div class="min-w-0">
					<h2 class="font-mono text-xs font-semibold uppercase tracking-wider text-primary">
						Verified Public Review Archive ({meta.filename})
					</h2>
					<p class="mt-1 text-xs text-base-content/75">
						Includes frozen <span class="font-mono">packages/contracts/</span>, Foundry size/test
						reports, <span class="font-mono">git-freeze-proof.txt</span>, protocol specs, and
						<span class="font-mono">SHA256SUMS.txt</span>. Built with
						<span class="font-mono">--public</span> privacy scrubbing (zero personal EOAs, zero keys,
						anonymized tar headers).
					</p>
				</div>
				<span class="badge badge-outline border-base-300 font-mono text-[11px]">
					{meta.bytes.toLocaleString('en-US')} bytes
				</span>
			</div>

			<div class="mt-4 grid gap-3 lg:grid-cols-2">
				<div class="min-w-0 rounded-lg border border-base-300 bg-base-200/70 p-3">
					<div class="flex items-center justify-between gap-2">
						<span class="font-mono text-[11px] font-semibold uppercase text-base-content/65">
							Archive SHA-256
						</span>
						<button
							type="button"
							class="btn btn-ghost btn-xs h-6 min-h-0 px-2 font-mono text-[11px] text-primary print:hidden"
							onclick={() => copyText('sha256', meta.sha256)}
						>
							{copiedKey === 'sha256' ? 'Copied' : 'Copy SHA-256'}
						</button>
					</div>
					<code
						class="mt-1.5 block break-all font-mono text-xs text-primary"
						data-testid="audit-sha256"
					>
						{meta.sha256}
					</code>
				</div>

				<div class="min-w-0 rounded-lg border border-base-300 bg-base-200/70 p-3">
					<div class="flex items-center justify-between gap-2">
						<span class="font-mono text-[11px] font-semibold uppercase text-base-content/65">
							Download &amp; Verify Command
						</span>
						<button
							type="button"
							class="btn btn-ghost btn-xs h-6 min-h-0 px-2 font-mono text-[11px] text-primary print:hidden"
							onclick={() => copyText('verify-cmd', verifyCommand)}
						>
							{copiedKey === 'verify-cmd' ? 'Copied' : 'Copy Command'}
						</button>
					</div>
					<pre
						class="mt-1.5 overflow-x-auto font-mono text-[11px] leading-relaxed text-base-content/85"
					><code>{verifyCommand}</code></pre>
				</div>
			</div>
		</div>

		<!-- Responsible Disclosure & Compliance Notice -->
		<div
			class="mt-5 flex items-start gap-2.5 rounded-xl border border-warning/35 bg-warning/8 px-4 py-3 text-xs leading-relaxed text-base-content/85"
		>
			<span class="mt-0.5 inline-block h-2 w-2 shrink-0 rounded-full bg-warning"></span>
			<p>
				<strong class="font-semibold text-base-content">Transparent Review &amp; Disclosure:</strong>
				This package reflects an internal self-audit plus Slither, <span class="font-mono">forge lint</span>,
				and deep Foundry fuzz/invariant verification (5,000 fuzz runs, 512x100 stateful invariants, 0
				confirmed exploitable findings), not a completed third-party firm audit. Funding an independent
				external audit is Priority #1 for <span class="font-mono">PLATFORM_TREASURY</span> Safe inflows.
				Report vulnerabilities privately through
				<a
					href={meta.disclosureUrl}
					target="_blank"
					rel="noreferrer"
					class="font-semibold text-primary underline decoration-primary/40 underline-offset-2"
				>
					GitHub Private Vulnerability Reporting
				</a>
				or by email to
				<a
					href="mailto:flyingmongoose@degen-studio.com"
					class="font-semibold text-primary underline decoration-primary/40 underline-offset-2"
				>
					flyingmongoose@degen-studio.com</a>. Please do not report vulnerabilities in public issues.
				{#if !PLATFORM_TOKEN_DELISTED}
					Independent audit and bug-bounty grants are prioritized in Article II of the
					<a
						href="/genesis"
						class="font-semibold text-primary underline decoration-primary/40 underline-offset-2"
					>
						Genesis Charter
					</a>.
				{/if}
				Launches remain <strong class="text-primary">rug-resistant</strong> by verifiable
				on-chain design, never risk-free.
			</p>
		</div>
	</section>

	<!-- Mobile Collapsible Table of Contents -->
	<details
		bind:open={mobileTocOpen}
		class="rounded-2xl border border-base-300 bg-base-200/60 p-4 lg:hidden print:hidden"
		data-testid="audit-mobile-toc"
	>
		<summary class="flex cursor-pointer list-none items-center justify-between text-sm font-semibold">
			<span class="flex items-center gap-2">
				<span class="font-mono text-xs text-primary">TOC</span>
				<span>Audit Scope Sections ({doc.toc.length} headings)</span>
			</span>
			<span class="font-mono text-xs text-base-content/60">{mobileTocOpen ? 'Hide' : 'Show'}</span>
		</summary>
		<nav aria-label="Audit scope sections (mobile)" class="mt-3 border-t border-base-300/70 pt-3">
			<ul class="space-y-1 text-xs">
				{#each doc.toc as entry (entry.slug)}
					<li>
						<a
							href={`#${entry.slug}`}
							onclick={() => (mobileTocOpen = false)}
							class="block rounded-lg px-2.5 py-1.5 transition hover:bg-base-300/60 hover:text-primary {entry.level ===
							3
								? 'pl-5 text-base-content/70'
								: 'font-medium text-base-content/90'}"
						>
							{entry.label}
						</a>
					</li>
				{/each}
			</ul>
		</nav>
	</details>

	<!-- Two-Column Reader: Sticky Sidebar TOC + Full AUDIT_SCOPE.md Body -->
	<div class="lg:grid lg:grid-cols-[260px_minmax(0,1fr)] lg:items-start lg:gap-8">
		<aside
			class="hidden lg:sticky lg:top-20 lg:block print:hidden"
			aria-label="Audit Scope Sections"
			data-testid="audit-toc"
		>
			<div class="rounded-2xl border border-base-300 bg-base-200/60 p-4">
				<div class="flex items-center justify-between">
					<h2 class="font-mono text-xs font-semibold uppercase tracking-wider text-primary">
						Audit Scope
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
									class="block rounded-lg px-2.5 py-1.5 transition hover:bg-base-300/60 hover:text-primary {entry.level ===
									3
										? 'pl-5 text-[11px] text-base-content/65'
										: 'font-medium text-base-content/80'}"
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
			data-testid="audit-article"
		>
			{#each doc.blocks as block, blockIndex}
				{#if block.kind === 'heading'}
					{#if block.level === 2}
						<h2
							id={block.slug}
							class="scroll-mt-24 flex flex-wrap items-center gap-2.5 text-xl font-bold tracking-tight text-base-content sm:text-2xl {blockIndex ===
							0
								? ''
								: 'mt-10 border-t border-base-300/80 pt-7'}"
						>
							{#if block.sectionKey}
								<span
									class="inline-flex items-center rounded-md border border-primary/35 bg-primary/12 px-2 py-0.5 font-mono text-xs font-semibold text-primary"
								>
									§{block.sectionKey}
								</span>
							{/if}
							<span><WhitepaperInline tokens={block.text} /></span>
						</h2>
					{:else}
						<h3
							id={block.slug}
							class="mt-6 scroll-mt-24 text-base font-semibold text-base-content sm:text-lg"
						>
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
						<table class="w-full min-w-[460px] border-collapse text-left text-xs sm:text-sm">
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
				{:else if block.kind === 'code'}
					<div class="my-5 overflow-hidden rounded-xl border border-base-300 bg-base-100/90">
						<div
							class="flex items-center justify-between border-b border-base-300 bg-base-300/50 px-3.5 py-2"
						>
							<span class="font-mono text-[11px] font-semibold uppercase tracking-wider text-primary">
								{block.lang ?? 'shell'}
							</span>
							<button
								type="button"
								onclick={() => copyText(`code-${blockIndex}`, block.code)}
								class="btn btn-ghost btn-xs h-6 min-h-0 px-2 font-mono text-[11px] text-base-content/75 hover:text-primary print:hidden"
							>
								{copiedKey === `code-${blockIndex}` ? 'Copied' : 'Copy'}
							</button>
						</div>
						<pre
							class="overflow-x-auto p-4 font-mono text-xs leading-relaxed text-base-content/90 sm:text-[13px]"
						><code>{block.code}</code></pre>
					</div>
				{:else if block.kind === 'quote'}
					<blockquote
						class="my-4 rounded-r-xl border-l-4 border-primary/60 bg-base-100/60 px-4 py-3 text-sm text-base-content/85"
					>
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
				<span>TheSafe.st Open Security Review Package · Freeze {meta.freezeTag}</span>
				<div class="flex items-center gap-3 font-mono">
					<a href="/verify" class="text-primary hover:underline">Verify</a>
					<span class="text-base-content/30">|</span>
					{#if !PLATFORM_TOKEN_DELISTED}
						<a href="/genesis" class="text-primary hover:underline">Genesis Charter</a>
						<span class="text-base-content/30">|</span>
					{/if}
					<a href="/whitepaper" class="text-primary hover:underline">Whitepaper</a>
					<span class="text-base-content/30">|</span>
					<a href={meta.downloadPath} download={meta.filename} class="text-primary hover:underline">
						Download .tar.gz
					</a>
				</div>
			</div>
		</article>
	</div>
</div>
