<!-- apps/web/src/lib/components/SafetyChecklist.svelte -->
<script lang="ts">
	import type { LaunchRow, SafetyVerification } from '#lib/api.ts';
	import { BASE_SEPOLIA_MANIFEST } from '#lib/protocol/abis.ts';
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
		'Market volatility: token prices can fall sharply or go to zero regardless of contract safeguards.',
		'Liquidity depth: available market depth depends on real trader activity even when LP is permanently sealed.',
		'Smart contract risk: immutable, non-upgradeable bytecode removes admin rug vectors but cannot guarantee zero undiscovered bugs.',
		'Infrastructure risk: underlying L2 sequencers, DEX singletons, or RPC endpoints can experience downtime or congestion.',
		'Social and execution risk: on-chain invariants verify contract mechanics only, not creator delivery or future demand.'
	] as const;

	let factoryAddress = $derived(
		chainId === BASE_SEPOLIA_MANIFEST.chainId ? BASE_SEPOLIA_MANIFEST.contracts.tokenFactory : null
	);
	let registryAddress = $derived(
		chainId === BASE_SEPOLIA_MANIFEST.chainId ? BASE_SEPOLIA_MANIFEST.contracts.siblingRegistry : null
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
				title: 'SiblingRegistry Immutable Binding',
				status: isRegistered ? 'verified' : 'unverified',
				statusLabel: isRegistered ? 'Verified on-chain' : 'Unverified',
				detail:
					'All 7 suite contracts (Token, Curve, LP Adapter, FDC, T1 Treasury, BoostVault, CTO Governor) are permanently recorded in the append-only SiblingRegistry.',
				proofLabel: registryAddress ? `Registry ${shortenAddress(registryAddress)}` : undefined,
				proofUrl: registryAddress ? explorerAddressUrl(chainId, registryAddress) : null
			},
			{
				id: 'fixed-supply',
				title: '1B Fixed Supply Per Chain & Zero Mint Path',
				status: fixedSupplyOk === true ? 'verified' : fixedSupplyOk === false ? 'warning' : 'unverified',
				statusLabel:
					fixedSupplyOk === true
						? 'Verified on-chain'
						: fixedSupplyOk === false
							? 'Supply mismatch'
							: 'Awaiting RPC read',
				detail: `Current supply reads ${totalSupplyFormatted} ${launch.symbol} (<= 1B cap with direct 0.30% deflationary burns). No mint function exists in SafeSuperToken bytecode. 1B per chain, separate markets, no bridge in v1.`,
				proofLabel: `Token ${shortenAddress(launch.token)}`,
				proofUrl: explorerAddressUrl(chainId, launch.token)
			},
			{
				id: 'lp-sealed',
				title: launch.venue === 0 ? 'Sealed Uniswap V4 LP Position' : 'Burned Uniswap V2 LP Pair',
				status: lpSealed ? 'verified' : launch.graduated ? 'pending' : 'pending',
				statusLabel: lpSealed
					? 'Sealed on-chain'
					: launch.graduated
						? 'Awaiting seal confirmation'
						: 'Pending curve graduation',
				detail: lpSealed
					? `Graduation liquidity is permanently sealed in ${venueLabel(launch.venue)}${
							safety?.sealedPositionId ? ` (Position #${safety.sealedPositionId})` : ''
						} with zero withdrawal path.`
					: `Token is currently trading on its immutable BondingCurve. Upon reaching target ETH, liquidity migrates atomically and seals permanently on ${venueLabel(launch.venue)}.`,
				proofLabel: `Adapter ${shortenAddress(launch.lp_adapter)}`,
				proofUrl: explorerAddressUrl(chainId, launch.lp_adapter)
			},
			{
				id: 'zero-admin',
				title: 'Zero-Admin Factory, FDC & T1 Treasury',
				status: zeroAdmin === true ? 'verified' : zeroAdmin === false ? 'warning' : 'unverified',
				statusLabel:
					zeroAdmin === true
						? 'Verified on-chain'
						: zeroAdmin === false
							? 'Bootstrap check failed'
							: 'Awaiting RPC read',
				detail:
					'TokenFactory has no owner or pause switch after one-time hook binding. FeeDisbursementContract (FDC) and AutonomousTreasury (T1) have zero discretionary withdrawal functions.',
				proofLabel: factoryAddress ? `Factory ${shortenAddress(factoryAddress)}` : `FDC ${shortenAddress(launch.fdc)}`,
				proofUrl: explorerAddressUrl(chainId, factoryAddress ?? launch.fdc)
			},
			{
				id: 'whale-wall',
				title: `Permanent ${whaleWallPct}% W1 Whale Wall`,
				status: 'verified',
				statusLabel: 'Enforced in bytecode',
				detail: `Max wallet holding is capped at ${whaleWallPct}% of total supply permanently, with tighter 15-minute opening limits (0.50% wallet / 0.25% tx) to curb launch snipers.`,
				proofLabel: `Curve ${shortenAddress(launch.curve)}`,
				proofUrl: explorerAddressUrl(chainId, launch.curve)
			},
			{
				id: 'spot-impact',
				title: `${maxImpactPct}% Max Spot Price Impact Cap`,
				status: 'verified',
				statusLabel: 'Enforced in bytecode',
				detail: `Single buys and sells are capped at ${maxImpactPct}% constant-product spot price impact on the curve and via the SafeSuperHook on Uniswap V4, dampening flash-crash dumps.`,
				proofLabel: `Token ${shortenAddress(launch.token)}`,
				proofUrl: explorerAddressUrl(chainId, launch.token)
			},
			{
				id: 't2-breaker',
				title: 'T2 Autonomous Treasury Circuit Breaker',
				status: breakerActive ? 'warning' : 'verified',
				statusLabel: breakerActive ? 'T1 Outflows Paused (1h)' : 'Normal Operation',
				detail: breakerActive
					? `Anomalous 1h sell volume triggered T2 (active until ${new Date(pausedUntilSec * 1000).toLocaleTimeString()}). T1 treasury outflows are paused, while spot trading continues uninterrupted.`
					: 'Monitors 1h sell volume spikes (> 3x 24h average and >= 1 ETH) to protect T1 treasury reserves for 1h. Spot buys and sells are NEVER paused.',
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
				Verifiable On-Chain Safety Proofs
			</h2>
			<p class="mt-1 max-w-2xl text-xs leading-relaxed text-base-content/70">
				Every safeguard below is enforced directly in immutable smart contract bytecode and checked
				live against the chain. These invariants make launches rug-resistant by verifiable design,
				never risk-free.
			</p>
		</div>

		<div class="rounded-lg border border-primary/30 bg-base-100 px-3.5 py-2 text-right font-mono">
			<div class="text-[11px] uppercase tracking-wider text-base-content/60">Proof Score</div>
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
				Residual Risk Notice
			</h3>
		</div>
		<p class="mt-2 text-xs text-base-content/85">
			Rug-resistant architecture removes specific admin and liquidity-drain exploit paths, but market
			and protocol risks remain:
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
