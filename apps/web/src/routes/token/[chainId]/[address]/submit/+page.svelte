<!-- apps/web/src/routes/token/[chainId]/[address]/submit/+page.svelte -->
<script lang="ts">
	import { page } from '$app/state';
	import { isAddress, type Address, type Hex } from 'viem';

	import {
		getLaunchDetail,
		getTokenMetadata,
		tokenlistUrl,
		tokenLogoUrl,
		uploadTokenMetadata,
		type TokenMetadataView
	} from '#lib/api.ts';
	import LaunchMetadataCard from '#lib/components/LaunchMetadataCard.svelte';
	import { ABIS } from '#lib/protocol/abis.ts';
	import { DEFAULT_CHAIN_ID, getPublicClient } from '#lib/protocol/chains.ts';
	import { isPlatformToken } from '#lib/protocol/explorePin.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import {
		buildSubmissionKit,
		formatSubmissionKitPlainText,
		type SubmissionPlatformKit
	} from '#lib/protocol/submissionKit.ts';
	import {
		bytesToBase64,
		sha256Hex,
		tokenMetadataSigningMessage,
		validateOptionalHttpsUrl
	} from '#lib/protocol/tokenMetadata.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	let chainId = $derived(
		Number.parseInt(page.params.chainId ?? String(DEFAULT_CHAIN_ID), 10) || DEFAULT_CHAIN_ID
	);
	let token = $derived(page.params.address ?? '');

	interface TokenIdentity {
		token: string;
		name: string;
		symbol: string;
	}

	let identity = $state<TokenIdentity | null>(null);
	let metadata = $state<TokenMetadataView | null>(null);
	let loading = $state(true);
	let errorMsg = $state<string | null>(null);
	let logoBroken = $state(false);
	let copiedKey = $state<string | null>(null);
	let copyTimer: ReturnType<typeof setTimeout> | null = null;

	// Admin-free creator/CTO-owner metadata editor state.
	let editorOpen = $state(false);
	let logoFile = $state<{ name: string; bytes: Uint8Array } | null>(null);
	let logoPreviewUrl = $state<string | null>(null);
	let logoError = $state<string | null>(null);
	let socialsOpen = $state(true);
	let socials = $state({
		website: '',
		xUrl: '',
		telegramUrl: '',
		discordUrl: '',
		farcasterUrl: '',
		githubUrl: ''
	});
	let description = $state('');
	let savingMeta = $state(false);
	let saveMetaStatus = $state<string | null>(null);
	let saveMetaError = $state<string | null>(null);

	let loadCounter = 0;
	$effect(() => {
		const req = ++loadCounter;
		loading = true;
		errorMsg = null;
		logoBroken = false;
		if (!isAddress(token)) {
			identity = null;
			metadata = null;
			errorMsg = 'That token address is not valid.';
			loading = false;
			return;
		}
		void (async () => {
			try {
				const [apiDetail, meta] = await Promise.all([
					getLaunchDetail(chainId, token).catch(() => null),
					getTokenMetadata(chainId, token).catch(() => null)
				]);
				if (req !== loadCounter) return;
				let resolved: TokenIdentity | null = apiDetail
					? { token: apiDetail.launch.token, name: apiDetail.launch.name, symbol: apiDetail.launch.symbol }
					: null;
				if (!resolved) {
					// On-chain fallback so the submission kit works even when the API is offline.
					const client = getPublicClient(chainId);
					const addr = token as Address;
					const [name, symbol] = (await Promise.all([
						client.readContract({ address: addr, abi: ABIS.safeSuperToken, functionName: 'name' }),
						client.readContract({ address: addr, abi: ABIS.safeSuperToken, functionName: 'symbol' })
					])) as [string, string];
					if (req !== loadCounter) return;
					resolved = { token, name, symbol };
				}
				identity = resolved;
				metadata = meta;
				if (meta) {
					socials = {
						website: meta.website ?? '',
						xUrl: meta.xUrl ?? '',
						telegramUrl: meta.telegramUrl ?? '',
						discordUrl: meta.discordUrl ?? '',
						farcasterUrl: meta.farcasterUrl ?? '',
						githubUrl: meta.githubUrl ?? ''
					};
					description = meta.description ?? '';
				}
			} catch {
				if (req === loadCounter) errorMsg = 'Could not load this token right now. Try again.';
			} finally {
				if (req === loadCounter) loading = false;
			}
		})();
	});

	async function saveMetadata() {
		saveMetaError = null;
		saveMetaStatus = null;
		if (!wallet.isConnected || !wallet.address) {
			saveMetaError = 'Connect the token creator or community owner wallet first.';
			return;
		}
		const fields = [
			['Website', socials.website],
			['X', socials.xUrl],
			['Telegram', socials.telegramUrl],
			['Discord', socials.discordUrl],
			['Farcaster', socials.farcasterUrl],
			['GitHub', socials.githubUrl]
		] as const;
		for (const [label, raw] of fields) {
			const bad = validateOptionalHttpsUrl(label, raw);
			if (bad) {
				saveMetaError = bad;
				return;
			}
		}
		savingMeta = true;
		try {
			const logoSha256 = logoFile ? await sha256Hex(logoFile.bytes) : '';
			const message = tokenMetadataSigningMessage({
				chainId,
				token,
				logoSha256,
				website: socials.website.trim(),
				xUrl: socials.xUrl.trim(),
				telegramUrl: socials.telegramUrl.trim(),
				discordUrl: socials.discordUrl.trim(),
				farcasterUrl: socials.farcasterUrl.trim(),
				githubUrl: socials.githubUrl.trim(),
				description: description.trim()
			});
			const signature = (await wallet.getWalletClient(chainId).signMessage({
				account: wallet.address,
				message
			})) as Hex;
			await uploadTokenMetadata(chainId, token, {
				author: wallet.address,
				signature,
				logoBase64: logoFile ? bytesToBase64(logoFile.bytes) : null,
				website: socials.website.trim(),
				xUrl: socials.xUrl.trim(),
				telegramUrl: socials.telegramUrl.trim(),
				discordUrl: socials.discordUrl.trim(),
				farcasterUrl: socials.farcasterUrl.trim(),
				githubUrl: socials.githubUrl.trim(),
				description: description.trim()
			});
			metadata = await getTokenMetadata(chainId, token).catch(() => metadata);
			logoBroken = false;
			saveMetaStatus = 'Saved and added to the public tokenlist.';
		} catch (err) {
			saveMetaError = decodeProtocolError(err, 'Could not save token logo and links.');
		} finally {
			savingMeta = false;
		}
	}

	// Copyable field kits per platform. Nothing here submits a form for you;
	// you copy the fields and paste them into each site yourself.
	let kits = $derived.by((): SubmissionPlatformKit[] => {
		if (!identity) return [];
		const l = identity;
		return buildSubmissionKit({
			chainId,
			tokenAddress: l.token,
			name: l.name,
			symbol: l.symbol,
			description: metadata?.description ?? undefined,
			website: metadata?.website ?? undefined,
			logoUrl:
				metadata?.logoUrl ??
				(isPlatformToken(l.token) ? 'https://thesafe.st/logo.svg' : tokenLogoUrl(chainId, l.token)),
			xUrl: metadata?.xUrl ?? undefined,
			telegramUrl: metadata?.telegramUrl ?? undefined,
			discordUrl: metadata?.discordUrl ?? undefined,
			farcasterUrl: metadata?.farcasterUrl ?? undefined,
			githubUrl: metadata?.githubUrl ?? undefined
		});
	});

	let logoSrc = $derived(isPlatformToken(token) ? '/logo.svg' : metadata?.logoUrl ?? tokenLogoUrl(chainId, token));

	async function copyText(key: string, text: string) {
		try {
			await navigator.clipboard.writeText(text);
			copiedKey = key;
			if (copyTimer !== null) clearTimeout(copyTimer);
			copyTimer = setTimeout(() => {
				copiedKey = null;
				copyTimer = null;
			}, 1500);
		} catch {
			// Clipboard unavailable: silently no-op.
		}
	}

	// Stable clipboard key for one field of one platform kit.
	function kitFieldKey(platform: string, label: string): string {
		return `${platform}:${label}`;
	}
</script>

<div class="mx-auto max-w-3xl space-y-5">
	<div class="flex flex-wrap items-center justify-between gap-3">
		<div>
			<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-3xl">Listing and Logo Kit</h1>
			{#if identity}
				<p class="mt-1 text-sm text-base-content/70">
					Copy-ready info for {identity.name} (${identity.symbol}) so explorers and price
					sites can show the right name, logo, and links.
				</p>
			{/if}
		</div>
		<a
			href="/token/{chainId}/{token}"
			class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs">&larr; Back to Token</a
		>
	</div>

	{#if loading}
		<div class="rounded-xl border border-base-300 bg-base-100 p-4 text-xs text-base-content/70">
			<span class="loading loading-spinner loading-xs"></span> Loading token info...
		</div>
	{:else if errorMsg}
		<div class="rounded-xl border border-error/40 bg-error/10 p-4 text-xs text-error">{errorMsg}</div>
	{:else if identity}
		<section class="flex flex-wrap items-center justify-between gap-4 rounded-xl border border-base-300 bg-base-200 p-5">
			<div class="flex min-w-0 items-center gap-4">
				{#if !logoBroken}
					<img
						src={logoSrc}
						alt="Token logo"
						class="h-14 w-14 shrink-0 rounded-xl border border-base-300 object-cover"
						onerror={() => (logoBroken = true)}
					/>
				{:else}
					<div class="flex h-14 w-14 shrink-0 items-center justify-center rounded-xl border border-base-300 bg-base-100 font-mono text-sm font-bold text-primary">
						{identity.symbol.slice(0, 4)}
					</div>
				{/if}
				<div class="min-w-0">
					<div class="truncate text-lg font-bold text-base-content">{identity.name}</div>
					<div class="font-mono text-sm text-primary">${identity.symbol}</div>
					<div class="mt-0.5 break-all font-mono text-[11px] text-base-content/55">{identity.token}</div>
				</div>
			</div>
			<a
				href={tokenlistUrl()}
				target="_blank"
				rel="noreferrer"
				class="btn btn-ghost btn-xs border border-base-300 font-mono"
				data-testid="public-tokenlist-link"
			>
				tokenlist.json &nearr;
			</a>
		</section>

		<div class="rounded-xl border border-info/35 bg-info/10 px-4 py-3 text-xs leading-relaxed text-base-content/85" role="status">
			<strong class="font-semibold text-base-content">Nothing is submitted for you.</strong>
			Copy each field below and paste it into the site's own token-update form. Every change is made by
			you on that site, and TheSafe.st never touches those accounts.
		</div>

		{#each kits as kit (kit.platform)}
			<section class="rounded-xl border border-base-300 bg-base-200 p-5" data-testid={"kit-" + kit.platform}>
				<div class="flex flex-wrap items-center justify-between gap-2">
					<h2 class="text-sm font-semibold text-base-content">{kit.platform}</h2>
					{#if kit.url}
						<a href={kit.url} target="_blank" rel="noreferrer" class="btn btn-ghost btn-xs border border-base-300">
							Open site &nearr;
						</a>
					{/if}
				</div>
				<p class="mt-1 text-xs text-base-content/65">{kit.note}</p>
				<div class="mt-3 space-y-2">
					{#each kit.fields as field (field.label)}
						<div class="rounded-lg border border-base-300 bg-base-100 p-2.5">
							<div class="text-[10px] uppercase text-base-content/55">{field.label}</div>
							<div class="mt-0.5 flex items-center gap-2">
								<code class="min-w-0 flex-1 break-all font-mono text-xs text-base-content">{field.value}</code>
								<button
									type="button"
									class="btn btn-ghost btn-xs shrink-0 border border-base-300"
									onclick={() => void copyText(kitFieldKey(kit.platform, field.label), field.value)}
								>
									{copiedKey === kitFieldKey(kit.platform, field.label) ? 'Copied' : 'Copy'}
								</button>
							</div>
							{#if field.hint}
								<div class="mt-0.5 text-[11px] text-base-content/55">{field.hint}</div>
							{/if}
						</div>
					{/each}
				</div>
				<button
					type="button"
					class="btn btn-outline btn-sm mt-3 w-full"
					onclick={() => void copyText(kit.platform, formatSubmissionKitPlainText(kit))}
				>
					{copiedKey === kit.platform ? 'Copied all fields' : 'Copy all fields as text'}
				</button>
			</section>
		{/each}

		<section class="rounded-xl border border-base-300 bg-base-200 p-5" data-testid="submit-metadata-editor">
			<button
				type="button"
				class="flex w-full items-center justify-between text-left"
				aria-expanded={editorOpen}
				onclick={() => (editorOpen = !editorOpen)}
			>
				<span>
					<span class="block text-sm font-semibold text-base-content">
						Upload or update logo and socials (creator or community owner)
					</span>
					<span class="mt-0.5 block text-[11px] text-base-content/60">
						Admin-free: sign with the token creator or active community takeover wallet.
					</span>
				</span>
				<span class="badge badge-outline badge-xs shrink-0 font-mono">{editorOpen ? 'OPEN' : 'CLOSED'}</span>
			</button>
			{#if editorOpen}
				<div class="mt-4 space-y-4 border-t border-base-300 pt-4">
					<LaunchMetadataCard
						bind:logoFile
						bind:logoPreviewUrl
						bind:logoError
						bind:socialsOpen
						bind:socials
						bind:description
					/>
					{#if saveMetaError}
						<div class="rounded-lg border border-error/40 bg-error/10 p-2.5 text-xs text-error">{saveMetaError}</div>
					{/if}
					{#if saveMetaStatus}
						<div class="rounded-lg border border-primary/40 bg-primary/10 p-2.5 text-xs text-primary">{saveMetaStatus}</div>
					{/if}
					<button
						type="button"
						class="btn btn-primary btn-sm w-full"
						disabled={savingMeta}
						onclick={() => void saveMetadata()}
					>
						{savingMeta ? 'Sign in wallet and saving...' : 'Sign and publish logo & links'}
					</button>
				</div>
			{/if}
		</section>

		<p class="text-[11px] leading-snug text-base-content/55">
			Fields come from the metadata this token published on TheSafe.st and are mirrored into our
			public Uniswap-format tokenlist.json.
		</p>
	{/if}
</div>