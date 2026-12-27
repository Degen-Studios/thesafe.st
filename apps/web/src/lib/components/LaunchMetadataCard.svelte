<!-- apps/web/src/lib/components/LaunchMetadataCard.svelte -->
<script lang="ts">
	import { ALLOWED_LOGO_MIME_TYPES, MAX_LOGO_RAW_BYTES } from '#lib/protocol/tokenMetadata.ts';

	// Optional token logo plus website/social links for the launch form. All state
	// is $bindable so the parent page keeps ownership and can publish it after
	// the launch transaction confirms.
	let {
		logoFile = $bindable(null),
		logoPreviewUrl = $bindable(null),
		logoError = $bindable(null),
		socialsOpen = $bindable(false),
		socials = $bindable({ website: '', xUrl: '', telegramUrl: '', discordUrl: '', farcasterUrl: '', githubUrl: '' }),
		description = $bindable('')
	}: {
		logoFile?: { name: string; bytes: Uint8Array } | null;
		logoPreviewUrl?: string | null;
		logoError?: string | null;
		socialsOpen?: boolean;
		socials?: {
			website: string; xUrl: string; telegramUrl: string;
			discordUrl: string; farcasterUrl: string; githubUrl: string;
		};
		description?: string;
	} = $props();

	const SOCIAL_FIELDS = [
		{ key: 'website', label: 'Website', placeholder: 'https://yoursite.com' },
		{ key: 'xUrl', label: 'X', placeholder: 'https://x.com/yourhandle' },
		{ key: 'telegramUrl', label: 'Telegram', placeholder: 'https://t.me/yourgroup' },
		{ key: 'discordUrl', label: 'Discord', placeholder: 'https://discord.gg/yourinvite' },
		{ key: 'farcasterUrl', label: 'Farcaster', placeholder: 'https://warpcast.com/yourhandle' },
		{ key: 'githubUrl', label: 'GitHub', placeholder: 'https://github.com/you/repo' }
	] as const;

	async function handleLogoFile(event: Event) {
		const input = event.target as HTMLInputElement;
		const file = input.files?.[0];
		input.value = '';
		logoError = null;
		if (!file) return;
		if (!(ALLOWED_LOGO_MIME_TYPES as readonly string[]).includes(file.type)) {
			logoError = 'Logo must be a PNG, JPEG, or WebP image.';
			return;
		}
		if (file.size > MAX_LOGO_RAW_BYTES) {
			logoError = 'Logo must be 2 MiB or smaller.';
			return;
		}
		try {
			const bytes = new Uint8Array(await file.arrayBuffer());
			if (logoPreviewUrl) URL.revokeObjectURL(logoPreviewUrl);
			logoFile = { name: file.name, bytes };
			logoPreviewUrl = URL.createObjectURL(file);
		} catch {
			logoError = 'Could not read that image. Try a different file.';
		}
	}

	function clearLogo() {
		if (logoPreviewUrl) URL.revokeObjectURL(logoPreviewUrl);
		logoFile = null;
		logoPreviewUrl = null;
		logoError = null;
	}
</script>

<!-- Optional logo -->
<div class="rounded-xl border border-base-300 bg-base-100 p-4">
	<div class="text-xs font-semibold text-base-content">Token logo (optional)</div>
	{#if logoFile}
		<div class="mt-2 flex items-center gap-3">
			<img src={logoPreviewUrl ?? ''} alt="Logo preview" class="h-12 w-12 rounded-lg border border-base-300 object-cover" />
			<span class="min-w-0 flex-1 truncate font-mono text-xs text-base-content/75">{logoFile.name}</span>
			<button type="button" class="btn btn-ghost btn-xs border border-base-300" onclick={clearLogo}>Clear</button>
		</div>
	{:else}
		<label class="mt-2 flex cursor-pointer items-center justify-center rounded-lg border border-dashed border-base-300 bg-base-200/60 px-4 py-3 text-xs text-base-content/65 transition hover:border-primary/50">
			<input type="file" class="hidden" accept="image/png,image/jpeg,image/webp" onchange={handleLogoFile} />
			Upload PNG, JPEG, or WebP (up to 2 MiB)
		</label>
	{/if}
	{#if logoError}
		<p class="mt-2 text-xs text-error">{logoError}</p>
	{/if}
	<p class="mt-2 text-[11px] text-base-content/55">
		Auto-resized to a clean 256x256 PNG and added to the public token list when your launch
		confirms.
	</p>
</div>

<!-- Optional links -->
<div class="rounded-xl border border-base-300 bg-base-200">
	<button
		type="button"
		class="flex w-full items-center justify-between p-4 text-left"
		aria-expanded={socialsOpen}
		onclick={() => (socialsOpen = !socialsOpen)}
	>
		<span class="text-sm font-semibold text-base-content">Add website &amp; socials (optional)</span>
		<span class="badge badge-outline badge-xs font-mono">{socialsOpen ? 'OPEN' : 'CLOSED'}</span>
	</button>
	{#if socialsOpen}
		<div class="grid gap-3 border-t border-base-300 p-4 sm:grid-cols-2">
			{#each SOCIAL_FIELDS as field (field.key)}
				<label class="block">
					<span class="mb-1.5 block text-xs font-semibold text-base-content">{field.label}</span>
					<input
						type="text"
						class="input input-bordered w-full bg-base-100 text-xs"
						bind:value={socials[field.key]}
						placeholder={field.placeholder}
					/>
				</label>
			{/each}
			<label class="block sm:col-span-2">
				<span class="mb-1.5 block text-xs font-semibold text-base-content">Description</span>
				<textarea
					class="textarea textarea-bordered w-full bg-base-100 text-xs"
					maxlength="500"
					rows="2"
					bind:value={description}
					placeholder="One short sentence about your token (500 characters max)."
				></textarea>
			</label>
			<p class="text-[11px] text-base-content/55 sm:col-span-2">
				Links must start with https://. Published right after your launch confirms.
			</p>
		</div>
	{/if}
</div>