<!-- apps/web/src/lib/components/CreatorUpdateComposer.svelte -->
<script lang="ts">
	import { isHex, keccak256, stringToHex, type Address, type Hex } from 'viem';

	import { publishCreatorUpdate, type LaunchRow } from '#lib/api.ts';
	import { ABIS } from '#lib/protocol/abis.ts';
	import {
		ALLOWED_UPDATE_PLATFORMS,
		buildCanonicalCreatorUpdate,
		computeCreatorUpdateHash,
		computeHandleCommitment,
		creatorUpdateSigningMessage,
		serializeCanonicalCreatorUpdate
	} from '#lib/protocol/creatorUpdate.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	type RunTxFn = (
		label: string,
		address: Address,
		abi: (typeof ABIS)[keyof typeof ABIS],
		functionName: string,
		args?: readonly unknown[]
	) => Promise<Hex | null>;

	let {
		chainId,
		launch,
		activeQuarter = 0,
		isOwner = false,
		busyAction = null,
		runTx,
		onLocalError,
		onPublished
	}: {
		chainId: number;
		launch: LaunchRow;
		activeQuarter?: number;
		isOwner?: boolean;
		busyAction?: string | null;
		runTx: RunTxFn;
		onLocalError: (msg: string) => void;
		onPublished?: () => void;
	} = $props();

	let mode = $state<'structured' | 'raw'>('structured');
	let title = $state('');
	let body = $state('');
	let channelPlatform = $state('');
	let channelUrl = $state('');
	let privacyMode = $state(false);
	let privateHandle = $state('');
	let privateSalt = $state('');
	let rawNote = $state('');
	let submitting = $state(false);
	let notice = $state<string | null>(null);
	let showPrivateSalt = $state(false);

	// Re-mask the salt whenever the privacy context changes so a revealed
	// secret never survives a mode, channel, token, chain, or wallet switch.
	$effect(() => {
		void privacyMode;
		void mode;
		void channelPlatform;
		void chainId;
		void launch.token;
		void wallet.address;
		showPrivateSalt = false;
	});

	let previewCommitment = $derived.by(() => {
		if (!title.trim() || !body.trim()) return null;
		const handleCommitment =
			privacyMode && channelPlatform && privateHandle.trim()
				? computeHandleCommitment(channelPlatform, privateHandle, privateSalt)
				: '';
		const canonical = buildCanonicalCreatorUpdate({
			chainId,
			token: launch.token as Address,
			quarterIndex: activeQuarter,
			publishedAtUnix: Math.floor(Date.now() / 1000),
			title,
			body,
			channelPlatform,
			channelUrl,
			handleCommitment,
			privacyMode
		});
		const json = serializeCanonicalCreatorUpdate(canonical);
		return computeCreatorUpdateHash(chainId, launch.token as Address, activeQuarter, json);
	});

	async function submitStructuredUpdate() {
		notice = null;
		if (!wallet.isConnected || !wallet.address) {
			onLocalError('Connect the current creator wallet to sign and publish an update.');
			return;
		}
		if (!title.trim() || title.trim().length > 140) {
			onLocalError('Enter an update title (1 to 140 characters).');
			return;
		}
		if (!body.trim() || body.trim().length > 4000) {
			onLocalError('Enter an update summary (1 to 4000 characters).');
			return;
		}
		if (!privacyMode && channelUrl.trim() && !channelUrl.trim().startsWith('https://')) {
			onLocalError('Social proof link must start with https://.');
			return;
		}

		submitting = true;
		try {
			const publishedAtUnix = Math.floor(Date.now() / 1000);
			const handleCommitment =
				privacyMode && channelPlatform && privateHandle.trim()
					? computeHandleCommitment(channelPlatform, privateHandle, privateSalt)
					: '';
			const canonical = buildCanonicalCreatorUpdate({
				chainId,
				token: launch.token as Address,
				quarterIndex: activeQuarter,
				publishedAtUnix,
				title,
				body,
				channelPlatform,
				channelUrl,
				handleCommitment,
				privacyMode
			});
			const canonicalJson = serializeCanonicalCreatorUpdate(canonical);
			const updateHash = computeCreatorUpdateHash(
				chainId,
				launch.token as Address,
				activeQuarter,
				canonicalJson
			);

			const walletClient = wallet.getWalletClient(chainId);
			const signature = await walletClient.signMessage({
				account: wallet.address,
				message: creatorUpdateSigningMessage(updateHash)
			});

			const txHash = await runTx(
				'postUpdate',
				launch.boost_vault as Address,
				ABIS.boostVault,
				'postUpdate',
				[updateHash]
			);
			if (!txHash) return;

			await publishCreatorUpdate(chainId, launch.token, {
				quarterIndex: activeQuarter,
				publishedAtUnix,
				title: canonical.title,
				body: canonical.body,
				channelPlatform: canonical.channelPlatform,
				channelUrl: canonical.channelUrl,
				handleCommitment: canonical.handleCommitment,
				privacyMode: canonical.privacyMode,
				author: wallet.address,
				signature,
				txHash
			});

			title = '';
			body = '';
			channelUrl = '';
			privateHandle = '';
			privateSalt = '';
			showPrivateSalt = false;
			notice = `Update verified on-chain and published (${updateHash.slice(0, 14)}...).`;
			onPublished?.();
		} catch (err) {
			onLocalError(err instanceof Error ? err.message : 'Failed to publish creator update.');
		} finally {
			submitting = false;
		}
	}

	async function submitRawUpdate() {
		notice = null;
		const trimmed = rawNote.trim();
		if (!trimmed) {
			onLocalError('Enter a raw 0x bytes32 hash, summary text, or IPFS CID to anchor on-chain.');
			return;
		}
		const contentHash =
			isHex(trimmed) && trimmed.length === 66 ? (trimmed as Hex) : keccak256(stringToHex(trimmed));
		const txHash = await runTx(
			'postUpdate',
			launch.boost_vault as Address,
			ABIS.boostVault,
			'postUpdate',
			[contentHash]
		);
		if (txHash) {
			rawNote = '';
			notice = `On-chain note published (${contentHash.slice(0, 14)}...).`;
			onPublished?.();
		}
	}
</script>

<div class="space-y-2 rounded-lg border border-base-300 bg-base-100/70 p-3" data-testid="creator-update-composer">
	<div class="flex flex-wrap items-center justify-between gap-2">
		<div>
			<span class="text-xs font-semibold text-base-content">Creator Progress Update</span>
			<span class="ml-1.5 text-[11px] text-base-content/60">At least 7 days apart, up to 3 per quarter</span>
		</div>
		<div class="flex gap-1">
			<button
				type="button"
				class="btn btn-xs font-mono {mode === 'structured' ? 'btn-accent' : 'btn-ghost border border-base-300'}"
				title="Structured signed update archived with an on-chain hash"
				onclick={() => (mode = 'structured')}
			>
				Standard Post
			</button>
			<button
				type="button"
				class="btn btn-xs font-mono {mode === 'raw' ? 'btn-accent' : 'btn-ghost border border-base-300'}"
				title="Post a raw note or hash directly to BoostVault.postUpdate(bytes32)"
				onclick={() => (mode = 'raw')}
			>
				Direct On-Chain Note
			</button>
		</div>
	</div>

	{#if mode === 'structured'}
		<div class="space-y-2">
			<input
				type="text"
				maxlength="140"
				class="input input-sm input-bordered w-full bg-base-100 text-xs"
				bind:value={title}
				placeholder="Update title (e.g. Q1 Liquidity & Listings)"
				aria-label="Creator update title"
			/>
			<textarea
				rows="3"
				maxlength="4000"
				class="textarea textarea-bordered w-full bg-base-100 text-xs leading-relaxed"
				bind:value={body}
				placeholder="Share what you shipped, release links, or community milestones..."
				aria-label="Creator update body"
			></textarea>

			<div class="grid gap-2 sm:grid-cols-2">
				<select
					class="select select-sm select-bordered w-full bg-base-100 font-mono text-xs"
					bind:value={channelPlatform}
					aria-label="Social proof channel"
				>
					{#each ALLOWED_UPDATE_PLATFORMS as opt (opt.value)}
						<option value={opt.value}>{opt.label}</option>
					{/each}
				</select>

				<label
					class="flex cursor-pointer items-center gap-2 rounded-lg border border-base-300 bg-base-100 px-2.5 text-xs"
					title="Hashes your handle locally in your browser so your public handle is not posted on-chain"
				>
					<input type="checkbox" class="checkbox checkbox-xs checkbox-accent" bind:checked={privacyMode} />
					<span class="text-base-content/80">Keep Social Handle Private</span>
				</label>
			</div>

			{#if channelPlatform}
				{#if privacyMode}
					<div class="grid gap-2 sm:grid-cols-2">
						<input
							type="text"
							class="input input-sm input-bordered w-full bg-base-100 font-mono text-xs"
							autocomplete="off"
							aria-label="Social handle (hidden on-chain)"
							bind:value={privateHandle}
							placeholder="Social handle (hidden on-chain)"
						/>
						<div class="flex min-w-0 items-center gap-1.5">
							<input
								type={showPrivateSalt ? 'text' : 'password'}
								autocomplete="off"
								spellcheck={false}
								class="input input-sm input-bordered min-w-0 flex-1 bg-base-100 font-mono text-xs"
								bind:value={privateSalt}
								placeholder="Optional secret passphrase (kept private)"
								aria-label="Optional secret passphrase (salt)"
								title="Optional private salt mixed into the hash; stays off-chain in your browser"
								data-testid="creator-private-salt-input"
							/>
							<button
								type="button"
								class="btn btn-ghost btn-xs font-mono shrink-0"
								data-testid="toggle-creator-private-salt"
								aria-pressed={showPrivateSalt}
								aria-label={showPrivateSalt ? 'Hide secret passphrase' : 'Show secret passphrase'}
								onclick={() => (showPrivateSalt = !showPrivateSalt)}
							>
								{showPrivateSalt ? 'Hide' : 'Show'}
							</button>
						</div>
					</div>
				{:else}
					<input
						type="url"
						class="input input-sm input-bordered w-full bg-base-100 font-mono text-xs"
						bind:value={channelUrl}
						placeholder="https://... link to your public post or release"
					/>
				{/if}
			{/if}

			{#if previewCommitment}
				<div
					class="rounded border border-base-300 bg-base-200/70 px-2.5 py-1.5 font-mono text-[10px] text-base-content/75 break-all"
					title="Canonical CreatorUpdateV1 commitment hash"
				>
					On-chain verification hash: <span class="text-accent">{previewCommitment}</span>
				</div>
			{/if}

			<button
				type="button"
				class="btn btn-sm btn-accent w-full font-mono text-xs"
				title="Signs the update and anchors its hash on-chain via BoostVault.postUpdate(bytes32)"
				disabled={busyAction !== null || submitting || !isOwner}
				onclick={submitStructuredUpdate}
			>
				{submitting ? 'Signing & Publishing...' : 'Sign & Publish Update'}
			</button>
		</div>
	{:else}
		<div class="flex gap-2">
			<input
				type="text"
				class="input input-sm input-bordered flex-1 bg-base-100 font-mono text-xs"
				bind:value={rawNote}
				placeholder="Short note, IPFS link, or 0x... hash"
			/>
			<button
				type="button"
				class="btn btn-sm btn-accent"
				disabled={busyAction !== null || !isOwner}
				onclick={submitRawUpdate}
			>
				Post On-Chain
			</button>
		</div>
		<p class="text-[11px] text-base-content/55">
			Direct fallback: writes straight to the blockchain without using the website server
			(<span class="font-mono">BoostVault.postUpdate(bytes32)</span>).
		</p>
	{/if}

	{#if notice}
		<p class="text-[11px] font-mono text-primary">{notice}</p>
	{/if}
</div>
