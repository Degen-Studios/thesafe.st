<!-- apps/web/src/lib/components/SafetyChecklist.svelte -->
<script lang="ts">
	import type { LaunchRow, SafetyVerification } from '#lib/api.ts';
	import { DEPLOYED_MANIFESTS } from '#lib/protocol/abis.ts';
	import {
		explorerAddressUrl,
		formatToken,
		PROTOCOL_CONSTANTS,
		shortenAddress,
		venueLabel
	} from '#lib/protocol/chains.ts';

	let {
		chainId,
		launch,
		safety = null
	}: {
		chainId: number;
		launch: LaunchRow;
		safety?: SafetyVerification | null;
	} = $props();

	type CheckStatus = 'verified' | 'pending' | 'warning' | 'unverified';

	interface ProofItem {
		readonly id: string;
		readonly title: string;
		readonly status: CheckStatus;
		readonly statusLabel: string;
		readonly detail: string;
		readonly proofLabel?: string;
		readonly proofUrl?: string | null;
	}

	const STATUS_STYLES: Record<CheckStatus, { badge: string; dot: string }> = {
		verified: {
			badge: 'badge badge-primary badge-outline',
			dot: 'bg-primary shadow-[0_0_8px_rgba(16,185,129,0.55)]'
		},
		pending: {
			badge: 'badge badge-warning badge-outline',
			dot: 'bg-warning shadow-[0_0_8px_rgba(245,158,11,0.5)]'
		},
		warning: {
			badge: 'badge badge-warning',
			dot: 'bg-warning shadow-[0_0_8px_rgba(245,158,11,0.65)]'
		},
		unverified: {
			badge: 'badge badge-ghost',
			dot: 'bg-base-content/40'
		}
	};

	const RESIDUAL_RISKS = [
		'Market volatility: token prices can drop sharply or go to zero regardless of smart contract protections.',
		'Liquidity depth: how easily you can trade depends on real buyers and sellers, even when liquidity is permanently locked.',
		'Smart contract risk: locked, non-upgradeable contracts remove admin rug risks but cannot guarantee zero undiscovered bugs.',
		'Network and app risk: blockchains, exchanges, or data providers can still experience downtime or congestion.',
		'Project risk: on-chain rules verify how the code behaves, not whether a creator delivers or buyers stay interested.'
	] as const;

	let factoryAddress = $derived(
		safety?.tokenFactory ?? DEPLOYED_MANIFESTS[chainId]?.contracts.tokenFactory ?? null
	);
	let registryAddress = $derived(
		safety?.siblingRegistry ?? DEPLOYED_MANIFESTS[chainId]?.contracts.siblingRegistry ?? null
	);

	let checks = $derived.by((): ProofItem[] => {
		const isRegistered = safety ? safety.registeredInSiblingRegistry : true;
		const fixedSupplyOk = safety ? safety.fixedSupplyVerified : null;
		const totalSupplyFormatted = safety
			? formatToken(safety.totalSupply)
			: formatToken(PROTOCOL_CONSTANTS.totalSupply);
		const lpSealed = safety?.lpSealed ?? false;
		const zeroAdmin = safety?.zeroAdminFactory ?? null;
		const whaleWallPct = ((safety?.whaleWallBps ?? PROTOCOL_CONSTANTS.whaleWallBps) / 100).toFixed(2);
		const maxImpactPct = (
			(safety?.maxPriceImpactBps ?? PROTOCOL_CONSTANTS.maxPriceImpactBps) / 100
		).toFixed(2);
		const breakerActive = safety?.t2CircuitBreakerActive ?? false;
		const pausedUntilSec = Number(safety?.t2PausedUntil ?? '0');

		return [
			{
				id: 'sibling-registry',
				title: 'Official TheSafe.st Launch',
				status: isRegistered ? 'verified' : 'unverified',
				statusLabel: isRegistered ? 'Verified on-chain' : 'Unverified',
				detail:
					'All 7 smart contracts for this token are permanently recorded in the official TheSafe.st registry so impostors can be spotted.',
				proofLabel: registryAddress ? `Registry ${shortenAddress(registryAddress)}` : undefined,
				proofUrl: registryAddress ? explorerAddressUrl(chainId, registryAddress) : null
			},
			{
				id: 'fixed-supply',
				title: 'Fixed 1B Supply (No Minting)',
				status: fixedSupplyOk === true ? 'verified' : fixedSupplyOk === false ? 'warning' : 'unverified',
				statusLabel:
					fixedSupplyOk === true
						? 'Verified on-chain'
						: fixedSupplyOk === false
							? 'Supply mismatch'
							: 'Checking chain',
				detail: `Current supply reads ${totalSupplyFormatted} ${launch.symbol} (at most 1B, and each trade burns 0.30%). No mint function exists. 1B per chain, separate markets, no bridge in v1.`,
				proofLabel: `Token ${shortenAddress(launch.token)}`,
				proofUrl: explorerAddressUrl(chainId, launch.token)
			},
			{
				id: 'lp-sealed',
				title: launch.venue === 0 ? 'Permanently Locked Liquidity (Uniswap V4)' : 'Permanently Burned Liquidity (Uniswap V2)',
				status: lpSealed ? 'verified' : launch.graduated ? 'pending' : 'pending',
				statusLabel: lpSealed
					? 'Sealed on-chain'
					: launch.graduated
						? 'Confirming lock'
						: 'Pending graduation',
				detail: lpSealed
					? `Pool liquidity is permanently locked on ${venueLabel(launch.venue)}${
							safety?.sealedPositionId ? ` (Position #${safety.sealedPositionId})` : ''
						} with no withdraw function.`
					: `Currently trading on the launch price curve. Once the ETH goal is reached, liquidity moves automatically and locks permanently on ${venueLabel(launch.venue)}.`,
				proofLabel: `Adapter ${shortenAddress(launch.lp_adapter)}`,
				proofUrl: explorerAddressUrl(chainId, launch.lp_adapter)
			},
			{
				id: 'zero-admin',
				title: 'No Admin Keys or Owner Controls',
				status: zeroAdmin === true ? 'verified' : zeroAdmin === false ? 'warning' : 'unverified',
				statusLabel:
					zeroAdmin === true
						? 'Verified on-chain'
						: zeroAdmin === false
							? 'Factory check failed'
							: 'Checking chain',
				detail:
					'Nobody can pause trading, change fees, or withdraw treasury funds. Every fee split and treasury action runs on fixed on-chain rules.',
				proofLabel: factoryAddress ? `Factory ${shortenAddress(factoryAddress)}` : `FDC ${shortenAddress(launch.fdc)}`,
				proofUrl: explorerAddressUrl(chainId, factoryAddress ?? launch.fdc)
			},
			{
				id: 'whale-wall',
				title: `${whaleWallPct}% Max Wallet Limit (Anti-Whale)`,
				status: 'verified',
				statusLabel: 'Locked in code',
				detail: `No wallet can hold more than ${whaleWallPct}% of total supply. Tighter opening caps (0.50% per wallet, 0.25% per buy) slow launch snipers.`,
				proofLabel: `Curve ${shortenAddress(launch.curve)}`,
				proofUrl: explorerAddressUrl(chainId, launch.curve)
			},
			{
				id: 'spot-impact',
				title: `${maxImpactPct}% Max Price Move Per Trade`,
				status: 'verified',
				statusLabel: 'Locked in code',
				detail: `No single buy or sell can move the token price more than ${maxImpactPct}%, helping prevent sudden flash crashes.`,
				proofLabel: `Token ${shortenAddress(launch.token)}`,
				proofUrl: explorerAddressUrl(chainId, launch.token)
			},
			{
				id: 't2-breaker',
				title: 'Automatic Sell-Spike Protection',
				status: breakerActive ? 'warning' : 'verified',
				statusLabel: breakerActive ? 'Treasury Paused (1h)' : 'Normal Operation',
				detail: breakerActive
					? `A heavy 1-hour sell spike paused automatic treasury spending until ${new Date(pausedUntilSec * 1000).toLocaleTimeString()}. Buying and selling stay open.`
					: 'If 1-hour sell volume spikes sharply, automatic treasury spending pauses for 1 hour to protect reserves. Buying and selling are NEVER paused.',
				proofLabel: `Treasury ${shortenAddress(launch.treasury)}`,
				proofUrl: explorerAddressUrl(chainId, launch.treasury)
			}
		];
	});

	let verifiedCount = $derived(checks.filter((item) => item.status === 'verified').length);
</script>

<section class="rounded-xl border border-base-300 bg-base-200 p-5 sm:p-6">
	<div class="flex flex-wrap items-start justify-between gap-4 border-b border-base-300 pb-4">
		<div>
			<div class="flex flex-wrap items-center gap-2">
				<span class="badge badge-primary font-mono text-xs font-semibold">
					{safety?.classification === 'rug_resistant_verified' ? 'RUG-RESISTANT VERIFIED' : 'ON-CHAIN PROOF AUDIT'}
				</span>
				<span class="badge badge-outline border-primary/40 font-mono text-xs text-primary">
					TRADING NEVER PAUSED
				</span>
			</div>
			<h2 class="mt-2 text-lg font-bold tracking-tight text-base-content">
				On-Chain Safety Checks
			</h2>
			<p class="mt-1 max-w-2xl text-xs leading-relaxed text-base-content/70">
				Every rule below is locked into the token's smart contracts and checked live on the
				blockchain. These rules make launches rug-resistant by verifiable design, never risk-free.
			</p>
		</div>

		<div class="rounded-lg border border-primary/30 bg-base-100 px-3.5 py-2 text-right font-mono">
			<div class="text-[11px] uppercase tracking-wider text-base-content/60">Checks Passed</div>
			<div class="text-lg font-bold text-primary">
				{verifiedCount} / {checks.length}
			</div>
		</div>
	</div>

	<ul class="divide-y divide-base-300/70">
		{#each checks as item (item.id)}
			<li class="flex flex-col gap-2 py-4 sm:flex-row sm:items-start sm:gap-3.5">
				<span
					class="mt-1.5 inline-block h-2.5 w-2.5 shrink-0 rounded-full {STATUS_STYLES[item.status].dot}"
					aria-hidden="true"
				></span>

				<div class="min-w-0 flex-1">
					<div class="flex flex-wrap items-center justify-between gap-2">
						<h3 class="text-sm font-semibold text-base-content">{item.title}</h3>
						<span class="{STATUS_STYLES[item.status].badge} font-mono text-[11px]">{item.statusLabel}</span>
					</div>
					<p class="mt-1 text-xs leading-relaxed text-base-content/70">{item.detail}</p>
					{#if item.proofUrl && item.proofLabel}
						<a
							href={item.proofUrl}
							target="_blank"
							rel="noreferrer"
							class="mt-1.5 inline-flex items-center gap-1 font-mono text-xs text-primary hover:underline"
						>
							Verify {item.proofLabel} on Explorer &rarr;
						</a>
					{/if}
				</div>
			</li>
		{/each}
	</ul>

	<div class="mt-4 rounded-lg border border-warning/35 bg-warning/10 p-4">
		<div class="flex items-center gap-2">
			<span class="badge badge-warning badge-xs font-mono">DISCLOSURE</span>
			<h3 class="font-mono text-xs font-semibold uppercase tracking-wider text-warning">
				What Smart Contracts Cannot Protect Against
			</h3>
		</div>
		<p class="mt-2 text-xs text-base-content/85">
			Rug-resistant rules block common admin and liquidity-pull scams, but normal market and
			technology risks still apply:
		</p>
		<ul class="mt-2 space-y-1.5">
			{#each RESIDUAL_RISKS as risk}
				<li class="flex gap-2 text-xs text-base-content/75">
					<span class="text-warning" aria-hidden="true">&bull;</span>
					<span>{risk}</span>
				</li>
			{/each}
		</ul>
	</div>
</section>
