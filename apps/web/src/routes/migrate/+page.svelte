<!-- apps/web/src/routes/migrate/+page.svelte -->
<script lang="ts">
	import { formatEther, isAddress, parseEther, type Address, type Hex } from 'viem';

	import { ABIS } from '#lib/protocol/abis.ts';
	import { explorerTxUrl, formatToken, getPublicClient, MIGRATION_CHAIN_ID, V11_MIGRATION_VAULT_ADDRESS, V11_SAFEST_TOKEN_ADDRESS, V1_SAFEST_BASE_ADDRESS } from '#lib/protocol/chains.ts';
	import { PLATFORM_TOKEN_DELISTED } from '#lib/protocol/explorePin.ts';
	import { decodeProtocolError } from '#lib/protocol/revertDecoder.ts';
	import { wallet } from '#lib/wallet.svelte.ts';

	// Migration always happens on Base, where the original v1 $SAFEST lives.
	const chainId = MIGRATION_CHAIN_ID;
	let vaultReady = V11_MIGRATION_VAULT_ADDRESS !== null;

	let loadCounter = 0;
	let loading = $state(false);
	let balanceError = $state<string | null>(null);
	let v1Balance = $state<bigint | null>(null);
	let v1Sellable = $state<bigint | null>(null);
	let eligible = $state<bigint | null>(null);
	let claimedWei = $state<bigint | null>(null);
	let remainingClaimable = $state<bigint | null>(null);
	let vaultBalance = $state<bigint | null>(null);
	let totalMigrated = $state<bigint | null>(null);
	let amountInput = $state('');
	let recipientInput = $state('');
	let migrating = $state(false);
	let txHash = $state<Hex | null>(null);
	let errorMsg = $state<string | null>(null);

	let amountWei = $derived.by(() => {
		try { const t = amountInput.trim(); return t ? parseEther(t) : 0n; } catch { return -1n; }
	});
	let txUrl = $derived(txHash ? explorerTxUrl(chainId, txHash) : null);
	let fullyMigrated = $derived(
		claimedWei !== null && claimedWei > 0n && remainingClaimable !== null && remainingClaimable === 0n
	);
	let canSubmit = $derived(
		vaultReady &&
			wallet.isConnected &&
			!migrating &&
			amountWei > 0n &&
			!fullyMigrated &&
			(remainingClaimable === null || amountWei <= remainingClaimable) &&
			(v1Balance === null || amountWei <= v1Balance)
	);

	async function loadState() {
		const req = ++loadCounter;
		errorMsg = null;
		if (!wallet.isConnected || !wallet.address) {
			v1Balance = null; v1Sellable = null; eligible = null; remainingClaimable = null; return;
		}
		loading = true;
		balanceError = null;
		try {
			const client = getPublicClient(chainId);
			const addr = wallet.address as Address;
			const v1 = V1_SAFEST_BASE_ADDRESS;
			const [bal, sell] = (await Promise.all([
				client.readContract({ address: v1, abi: ABIS.safeSuperToken, functionName: 'balanceOf', args: [addr] }),
				client.readContract({ address: v1, abi: ABIS.safeSuperToken, functionName: 'sellableBalanceOf', args: [addr] })
			])) as [bigint, bigint];
			if (req !== loadCounter) return;
			v1Balance = bal; v1Sellable = sell;
			const vault = V11_MIGRATION_VAULT_ADDRESS;
			if (vault) {
				const [elig, clm, rem, vb, tm] = (await Promise.all([
					client.readContract({ address: vault as Address, abi: ABIS.burnToClaimMigration, functionName: 'eligibleBalanceOf', args: [addr] }),
					client.readContract({ address: vault as Address, abi: ABIS.burnToClaimMigration, functionName: 'claimed', args: [addr] }),
					client.readContract({ address: vault as Address, abi: ABIS.burnToClaimMigration, functionName: 'remainingClaimableOf', args: [addr] }),
					client.readContract({ address: vault as Address, abi: ABIS.burnToClaimMigration, functionName: 'vaultBalance' }),
					client.readContract({ address: vault as Address, abi: ABIS.burnToClaimMigration, functionName: 'totalMigrated' })
				])) as [bigint, bigint, bigint, bigint, bigint];
				if (req !== loadCounter) return;
				eligible = elig; claimedWei = clm; remainingClaimable = rem; vaultBalance = vb; totalMigrated = tm;
			}
		} catch {
			if (req === loadCounter) balanceError = 'Could not read your balances right now. Try again.';
		} finally {
			if (req === loadCounter) loading = false;
		}
	}

	// Reload balances whenever the connected wallet changes.
	$effect(() => {
		void wallet.address;
		void loadState();
	});

	function fillMax() {
		const cap =
			remainingClaimable !== null && v1Balance !== null
				? remainingClaimable < v1Balance
					? remainingClaimable
					: v1Balance
				: (remainingClaimable ?? v1Balance);
		amountInput = cap !== null && cap > 0n ? formatEther(cap) : '';
	}

	async function submitMigration() {
		errorMsg = null;
		txHash = null;
		if (!wallet.address || !V11_MIGRATION_VAULT_ADDRESS) return;
		if (amountWei <= 0n) { errorMsg = 'Enter a valid amount to migrate.'; return; }
		const recipient = recipientInput.trim();
		if (recipient && !isAddress(recipient)) { errorMsg = 'Recipient must be a valid EVM address, or leave it empty to claim to your wallet.'; return; }
		if (wallet.chainId !== chainId) await wallet.switchChain(chainId);
		migrating = true;
		try {
			const publicClient = getPublicClient(chainId);
			const walletClient = wallet.getWalletClient(chainId);
			const vault = V11_MIGRATION_VAULT_ADDRESS as Address;
			const v1 = V1_SAFEST_BASE_ADDRESS;
			// Approve the migration vault to burn this amount of v1 $SAFEST.
			const allowance = (await publicClient.readContract({ address: v1, abi: ABIS.safeSuperToken, functionName: 'allowance', args: [wallet.address, vault] })) as bigint;
			if (allowance < amountWei) {
				const approve = await publicClient.simulateContract({ address: v1, abi: ABIS.safeSuperToken, functionName: 'approve', args: [vault, amountWei], account: wallet.address });
				const approveHash = await walletClient.writeContract(approve.request);
				await publicClient.waitForTransactionReceipt({ hash: approveHash });
			}
			// Burn v1 and claim v1.1 in one transaction: to this wallet or a recipient.
			let hash: Hex;
			if (recipient) {
				const sim = await publicClient.simulateContract({ address: vault, abi: ABIS.burnToClaimMigration, functionName: 'migrateTo', args: [amountWei, recipient as Address], account: wallet.address });
				hash = await walletClient.writeContract(sim.request);
			} else {
				const sim = await publicClient.simulateContract({ address: vault, abi: ABIS.burnToClaimMigration, functionName: 'migrate', args: [amountWei], account: wallet.address });
				hash = await walletClient.writeContract(sim.request);
			}
			txHash = hash;
			await publicClient.waitForTransactionReceipt({ hash });
			await loadState();
		} catch (err) {
			errorMsg = decodeProtocolError(err, 'Migration reverted or rejected.');
		} finally {
			migrating = false;
		}
	}
</script>

<div class="mx-auto max-w-3xl space-y-5">
	<div class="flex flex-wrap items-center justify-between gap-3">
		<div>
			<h1 class="text-2xl font-bold tracking-tight text-base-content sm:text-3xl">$SAFEST v1 to v1.1 Migration</h1>
			<p class="mt-1 text-sm text-base-content/70">Exchange your Base v1 $SAFEST for v1.1 $SAFEST one to one. No snapshots, no deadlines, no admin.</p>
		</div>
		<a href="/" class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs">&larr; Back to Explorer</a>
	</div>

	<section class="rounded-xl border border-base-300 bg-base-200 p-5">
		<h2 class="text-sm font-semibold text-base-content">Why $SAFEST is upgrading to v1.1</h2>
		<ul class="mt-2 space-y-1.5 text-xs leading-relaxed text-base-content/80">
			<li>Curve share drops from 83.3% to 50%, so more of every buy reaches the permanent pool.</li>
			<li>Velocity lockup: tokens bought faster lock longer (scaling within 3 to 14 days), then unlock steadily.</li>
			<li>Opening caps stay in force until 25% of the curve is sold, slowing sniping at launch.</li>
			<li>Single-chain focus: $SAFEST now lives on Base, with one clean market and one vault.</li>
		</ul>
	</section>

	<section class="rounded-xl border border-base-300 bg-base-200 p-5">
		<h2 class="text-sm font-semibold text-base-content">Migration rules (all enforced on-chain)</h2>
		<ul class="mt-2 space-y-1.5 text-xs leading-relaxed text-base-content/80">
			<li>1:1 permissionless burn-to-claim: burn v1 $SAFEST, receive the same amount of v1.1 $SAFEST.</li>
			<li>Your v1.1 tokens are unlocked the moment you claim them.</li>
			<li>Zero admin keys, zero off-chain snapshots, zero deadline. The contract is the only rule.</li>
			<li>An on-chain pre-launch cutoff cap (your balance at the cutoff) prevents post-launch arbitrage claims.</li>
			<li>Rug-resistant by verifiable on-chain design, not risk-free. v1 $SAFEST on Robinhood Chain keeps trading normally.</li>
		</ul>
	</section>

	{#if PLATFORM_TOKEN_DELISTED}
		<div class="rounded-xl border border-warning/40 bg-warning/10 px-4 py-3 text-xs leading-relaxed text-base-content/90" role="status" data-testid="migrate-delisted-banner">
			<strong class="font-semibold text-warning">$SAFEST is currently delisted from the website.</strong>
			Migration is on hold while protocol upgrades are under review. Existing holders can check their balance below or sell unlocked tokens back to the bonding curve once their lockup expires.
		</div>
	{:else if !vaultReady}
		<div class="rounded-xl border border-info/35 bg-info/10 px-4 py-3 text-xs leading-relaxed text-base-content/85" role="status" data-testid="migrate-prelaunch-banner">
			<strong class="font-semibold text-base-content">Migration opens when v1.1 $SAFEST launches on Base.</strong>
			The vault address is not published yet. You can still check your v1 $SAFEST balance below; the claim buttons switch on automatically once the vault is live.
		</div>
	{/if}

	{#if !wallet.isConnected}
		<div class="rounded-xl border border-base-300 bg-base-100 p-4 text-xs text-base-content/70">Connect the wallet that holds v1 $SAFEST on Base to see your balance and migrate.</div>
	{:else if loading}
		<div class="rounded-xl border border-base-300 bg-base-100 p-4 text-xs text-base-content/70"><span class="loading loading-spinner loading-xs"></span> Reading your on-chain balances...</div>
	{:else if balanceError}
		<div class="rounded-xl border border-error/40 bg-error/10 p-4 text-xs text-error">{balanceError}</div>
	{:else}
		<section class="rounded-xl border border-base-300 bg-base-200 p-5" data-testid="migrate-balance-card">
			<h2 class="text-sm font-semibold text-base-content">Your v1 $SAFEST on Base</h2>
			<div class="mt-2 grid grid-cols-2 gap-2 font-mono text-xs">
				<div class="rounded-lg border border-base-300 bg-base-100 p-3"><div class="text-[10px] uppercase text-base-content/55">Total balance</div><div class="mt-0.5 text-sm text-base-content">{v1Balance !== null ? formatToken(v1Balance) : '0'}</div></div>
				<div class="rounded-lg border border-base-300 bg-base-100 p-3"><div class="text-[10px] uppercase text-base-content/55">Unlocked now</div><div class="mt-0.5 text-sm text-primary">{v1Sellable !== null ? formatToken(v1Sellable) : '0'}</div></div>
			</div>
		</section>

		{#if vaultReady}
			<section class="space-y-3 rounded-xl border border-base-300 bg-base-200 p-5">
				<h2 class="text-sm font-semibold text-base-content">Burn v1, claim v1.1</h2>
				<div class="grid grid-cols-2 gap-2 font-mono text-[11px] text-base-content/75 sm:grid-cols-4">
					<div>Eligible: {eligible !== null ? formatToken(eligible) : '-'}</div>
					<div>Left to claim: {remainingClaimable !== null ? formatToken(remainingClaimable) : '-'}</div>
					<div>Vault: {vaultBalance !== null ? formatToken(vaultBalance) : '-'}</div>
					<div>Migrated: {totalMigrated !== null ? formatToken(totalMigrated) : '-'}</div>
				</div>
				{#if fullyMigrated}
					<p class="text-xs text-base-content/70" data-testid="migrate-already-claimed">This wallet has migrated its full eligible balance ({claimedWei !== null ? formatToken(claimedWei) : '0'} $SAFEST).</p>
				{:else if claimedWei !== null && claimedWei > 0n}
					<p class="text-xs text-base-content/70">Already migrated: {formatToken(claimedWei)} $SAFEST. You can migrate the rest anytime.</p>
				{/if}
				{#if V11_SAFEST_TOKEN_ADDRESS}
					<p class="font-mono text-[11px] text-base-content/55">v1.1 token: {V11_SAFEST_TOKEN_ADDRESS}</p>
				{/if}
				<label class="block">
					<span class="mb-1 block text-xs font-semibold text-base-content">Amount of v1 $SAFEST to burn</span>
					<div class="flex gap-2">
						<input type="text" inputmode="decimal" class="input input-bordered w-full bg-base-100 font-mono text-sm" bind:value={amountInput} placeholder="0" />
						<button type="button" class="btn btn-ghost btn-sm border border-base-300" onclick={fillMax}>Max</button>
					</div>
				</label>
				<label class="block">
					<span class="mb-1 block text-xs font-semibold text-base-content">Recipient address (optional, defaults to your wallet)</span>
					<input type="text" class="input input-bordered w-full bg-base-100 font-mono text-xs" bind:value={recipientInput} placeholder="0x..." />
				</label>
				{#if errorMsg}
					<div class="rounded-lg border border-error/40 bg-error/10 p-2.5 text-xs text-error">{errorMsg}</div>
				{/if}
				{#if txHash}
					<div class="rounded-lg border border-primary/40 bg-primary/10 p-2.5 font-mono text-xs text-primary" data-testid="migrate-tx">Migration confirmed.{#if txUrl} <a href={txUrl} target="_blank" rel="noreferrer" class="underline">View on BaseScan</a>{/if}</div>
				{/if}
				<button type="button" class="btn btn-primary w-full" disabled={!canSubmit} onclick={() => void submitMigration()} data-testid="migrate-submit-btn">
					{migrating ? 'Confirming in Wallet...' : 'Approve & Burn to Claim v1.1 $SAFEST'}
				</button>
				<p class="text-[11px] leading-snug text-base-content/55">First migration sends one approve transaction, then one burn-and-claim transaction. Both run on Base and are verifiable on BaseScan.</p>
			</section>
		{/if}
	{/if}
</div>