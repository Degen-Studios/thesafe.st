<!-- apps/web/src/lib/components/CurvePriceChart.svelte -->
<script lang="ts">
	import type { TradeRow } from '#lib/api.ts';
	import {
		CURVE_PRESETS,
		formatEth,
		formatToken,
		parseBigIntSafe
	} from '#lib/protocol/chains.ts';

	let {
		symbol,
		preset,
		graduated = false,
		ethRaised = '0',
		graduationTarget = '0',
		virtualEthReserve = '0',
		virtualTokenReserve = '0',
		trades = []
	}: {
		symbol: string;
		preset: number;
		graduated?: boolean;
		ethRaised?: string;
		graduationTarget?: string;
		virtualEthReserve?: string;
		virtualTokenReserve?: string;
		trades?: TradeRow[];
	} = $props();

	let viewMode = $state<'curve' | 'trades'>('curve');
	let hoveredIdx = $state<number | null>(null);

	const SVG_W = 600;
	const SVG_H = 210;
	const PAD_L = 56;
	const PAD_R = 18;
	const PAD_T = 18;
	const PAD_B = 30;
	const PLOT_W = SVG_W - PAD_L - PAD_R;
	const PLOT_H = SVG_H - PAD_T - PAD_B;

	function weiToEthFloat(weiStr: string | null | undefined): number {
		const wei = parseBigIntSafe(weiStr);
		if (wei <= 0n) return 0;
		const whole = Number(wei / 10n ** 18n);
		const frac = Number((wei % 10n ** 18n) / 10n ** 12n) / 1e6;
		return whole + frac;
	}

	let presetMeta = $derived(CURVE_PRESETS[preset] ?? CURVE_PRESETS[1]);
	let targetEth = $derived.by(() => {
		const liveTarget = weiToEthFloat(graduationTarget);
		return liveTarget > 0 ? liveTarget : presetMeta.targetEth;
	});
	let v0Eth = $derived(presetMeta.virtualEth);
	let raisedEth = $derived(graduated ? targetEth : Math.min(targetEth, weiToEthFloat(ethRaised)));
	let progressRatio = $derived(targetEth > 0 ? Math.min(1, Math.max(0, raisedEth / targetEth)) : 0);

	// Spot price in ETH per 1M tokens along constant-product curve: P(e) = (v0 + e)^2 / (v0 * 1000)
	function curvePricePerMillion(eth: number): number {
		const num = (v0Eth + eth) * (v0Eth + eth);
		return num / (v0Eth * 1000);
	}

	let launchPricePerM = $derived(curvePricePerMillion(0));
	let gradPricePerM = $derived(curvePricePerMillion(targetEth));

	let liveSpotPricePerM = $derived.by(() => {
		const vEth = weiToEthFloat(virtualEthReserve);
		const vTok = weiToEthFloat(virtualTokenReserve);
		if (vEth > 0 && vTok > 0) {
			return (vEth / vTok) * 1_000_000;
		}
		return curvePricePerMillion(raisedEth);
	});

	let priceMultiple = $derived(launchPricePerM > 0 ? liveSpotPricePerM / launchPricePerM : 1);

	let curveGeometry = $derived.by(() => {
		const samples = 48;
		const maxP = gradPricePerM > 0 ? gradPricePerM : 1;
		const toX = (e: number) => PAD_L + (targetEth > 0 ? (e / targetEth) * PLOT_W : 0);
		const toY = (p: number) => PAD_T + PLOT_H - Math.min(1, Math.max(0, p / maxP)) * PLOT_H;

		const allPts: string[] = [];
		const filledPts: string[] = [];
		for (let i = 0; i <= samples; i += 1) {
			const e = (targetEth * i) / samples;
			const p = curvePricePerMillion(e);
			const x = toX(e);
			const y = toY(p);
			allPts.push(`${i === 0 ? 'M' : 'L'}${x.toFixed(1)},${y.toFixed(1)}`);
			if (e <= raisedEth) {
				filledPts.push(`${filledPts.length === 0 ? 'M' : 'L'}${x.toFixed(1)},${y.toFixed(1)}`);
			}
		}

		const curX = toX(raisedEth);
		const curY = toY(curvePricePerMillion(raisedEth));
		if (filledPts.length === 0) {
			filledPts.push(`M${PAD_L.toFixed(1)},${toY(launchPricePerM).toFixed(1)}`);
		}
		filledPts.push(`L${curX.toFixed(1)},${curY.toFixed(1)}`);

		const areaPath = `${filledPts.join(' ')} L${curX.toFixed(1)},${(PAD_T + PLOT_H).toFixed(1)} L${PAD_L.toFixed(1)},${(PAD_T + PLOT_H).toFixed(1)} Z`;
		return {
			fullLine: allPts.join(' '),
			filledLine: filledPts.join(' '),
			areaPath,
			curX,
			curY,
			gradX: toX(targetEth),
			gradY: toY(gradPricePerM)
		};
	});

	interface TradePoint {
		idx: number;
		trade: TradeRow;
		pricePerM: number;
		x: number;
		y: number;
	}

	let tradeStats = $derived.by(() => {
		const buys = trades.filter((t) => t.side === 'buy').length;
		const sells = trades.length - buys;
		const sorted = [...trades].sort((a, b) =>
			a.block_number !== b.block_number
				? a.block_number - b.block_number
				: a.log_index - b.log_index
		);
		const raw = sorted
			.map((trade) => {
				const eth = weiToEthFloat(trade.eth_amount);
				const tok = weiToEthFloat(trade.token_amount);
				const pricePerM = eth > 0 && tok > 0 ? (eth / tok) * 1_000_000 : 0;
				return { trade, pricePerM };
			})
			.filter((entry) => entry.pricePerM > 0);

		if (raw.length === 0) {
			return { buys, sells, points: [] as TradePoint[], linePath: '', minP: 0, maxP: 0, latest: null as TradePoint | null };
		}

		const prices = raw.map((r) => r.pricePerM);
		const minRaw = Math.min(...prices);
		const maxRaw = Math.max(...prices);
		const pad = maxRaw === minRaw ? maxRaw * 0.2 || 0.001 : (maxRaw - minRaw) * 0.12;
		const minP = Math.max(0, minRaw - pad);
		const maxP = maxRaw + pad;
		const span = maxP - minP || 1;

		const points: TradePoint[] = raw.map((entry, idx) => {
			const x =
				raw.length === 1
					? PAD_L + PLOT_W / 2
					: PAD_L + (idx / (raw.length - 1)) * PLOT_W;
			const y = PAD_T + PLOT_H - ((entry.pricePerM - minP) / span) * PLOT_H;
			return { idx, trade: entry.trade, pricePerM: entry.pricePerM, x, y };
		});

		const linePath = points
			.map((pt, idx) => `${idx === 0 ? 'M' : 'L'}${pt.x.toFixed(1)},${pt.y.toFixed(1)}`)
			.join(' ');

		return {
			buys,
			sells,
			points,
			linePath,
			minP,
			maxP,
			latest: points[points.length - 1] ?? null
		};
	});

	let hoveredPoint = $derived(
		hoveredIdx !== null ? (tradeStats.points[hoveredIdx] ?? null) : null
	);
	let activeTradePoint = $derived(hoveredPoint ?? tradeStats.latest);
	let curveGridLines = $derived(
		[0, 0.25, 0.5, 0.75, 1].map((step) => ({
			step,
			y: PAD_T + PLOT_H * (1 - step),
			label: formatPricePerM(gradPricePerM * step)
		}))
	);
	let tradeGridLines = $derived(
		[0, 0.5, 1].map((step) => ({
			step,
			y: PAD_T + PLOT_H * (1 - step),
			label: formatPricePerM(tradeStats.minP + (tradeStats.maxP - tradeStats.minP) * step)
		}))
	);

	function formatPricePerM(val: number): string {
		if (!Number.isFinite(val) || val <= 0) return '0';
		if (val >= 0.1) return val.toFixed(4);
		if (val >= 0.001) return val.toFixed(5);
		return val.toFixed(6);
	}
</script>

<section class="rounded-xl border border-base-300 bg-base-200 p-5" data-testid="curve-price-chart">
	<div class="flex flex-wrap items-start justify-between gap-3">
		<div>
			<h2 class="text-base font-semibold text-base-content">Bonding Curve & Trade Price</h2>
			<p class="mt-0.5 text-xs text-base-content/65">
				Constant-product curve ({v0Eth} ETH virtual / {targetEth.toFixed(0)} ETH target, 25x full ramp).
			</p>
		</div>

		<div class="join">
			<button
				type="button"
				class="btn btn-xs join-item font-mono {viewMode === 'curve'
					? 'btn-primary'
					: 'btn-ghost border border-base-300'}"
				onclick={() => (viewMode = 'curve')}
			>
				Curve Path
			</button>
			<button
				type="button"
				class="btn btn-xs join-item font-mono {viewMode === 'trades'
					? 'btn-primary'
					: 'btn-ghost border border-base-300'}"
				onclick={() => (viewMode = 'trades')}
			>
				Trade Prices ({tradeStats.points.length})
			</button>
		</div>
	</div>

	<div class="mt-3 grid grid-cols-3 gap-2 font-mono text-xs">
		<div class="rounded-lg border border-base-300 bg-base-100 px-3 py-2">
			<div class="text-[10px] uppercase text-base-content/55">Spot / 1M {symbol}</div>
			<div class="mt-0.5 font-semibold text-primary">{formatPricePerM(liveSpotPricePerM)} ETH</div>
		</div>
		<div class="rounded-lg border border-base-300 bg-base-100 px-3 py-2">
			<div class="text-[10px] uppercase text-base-content/55">Vs. Launch Price</div>
			<div class="mt-0.5 font-semibold text-base-content">
				{graduated ? 'GRADUATED' : `${priceMultiple.toFixed(2)}x`}
			</div>
		</div>
		<div class="rounded-lg border border-base-300 bg-base-100 px-3 py-2">
			<div class="text-[10px] uppercase text-base-content/55">Indexed Flow</div>
			<div class="mt-0.5 font-semibold">
				<span class="text-primary">{tradeStats.buys}B</span>
				<span class="text-base-content/40"> / </span>
				<span class="text-error">{tradeStats.sells}S</span>
			</div>
		</div>
	</div>

	<div class="mt-4 rounded-lg border border-base-300 bg-base-100 p-2">
		{#if viewMode === 'curve'}
			<svg
				viewBox="0 0 {SVG_W} {SVG_H}"
				class="h-52 w-full overflow-visible"
				role="img"
				aria-label="Bonding curve price trajectory for {symbol}: {raisedEth.toFixed(3)} of {targetEth.toFixed(0)} ETH raised ({(progressRatio * 100).toFixed(1)}%)"
			>
				<title>Bonding curve price trajectory for {symbol}</title>
				<defs>
					<linearGradient id="curveFillGrad" x1="0" y1="0" x2="0" y2="1">
						<stop offset="0%" stop-color="#10B981" stop-opacity="0.32" />
						<stop offset="100%" stop-color="#10B981" stop-opacity="0.02" />
					</linearGradient>
				</defs>

				{#each curveGridLines as row (row.step)}
					<line
						x1={PAD_L}
						y1={row.y}
						x2={PAD_L + PLOT_W}
						y2={row.y}
						stroke="currentColor"
						stroke-opacity="0.1"
						stroke-dasharray={row.step === 0 ? undefined : '3 4'}
					/>
					<text
						x={PAD_L - 8}
						y={row.y + 3}
						text-anchor="end"
						fill="currentColor"
						fill-opacity="0.55"
						font-size="9"
						font-family="JetBrains Mono, monospace"
					>
						{row.label}
					</text>
				{/each}

				<path d={curveGeometry.areaPath} fill="url(#curveFillGrad)" />
				<path
					d={curveGeometry.fullLine}
					fill="none"
					stroke="currentColor"
					stroke-opacity="0.28"
					stroke-width="2"
					stroke-dasharray="5 4"
				/>
				<path
					d={curveGeometry.filledLine}
					fill="none"
					stroke="#10B981"
					stroke-width="2.5"
					stroke-linecap="round"
				/>

				<!-- Graduation milestone marker -->
				<circle
					cx={curveGeometry.gradX}
					cy={curveGeometry.gradY}
					r="4"
					fill={graduated ? '#10B981' : '#F59E0B'}
					fill-opacity="0.85"
				/>
				<text
					x={curveGeometry.gradX - 6}
					y={curveGeometry.gradY - 8}
					text-anchor="end"
					fill={graduated ? '#10B981' : '#F59E0B'}
					font-size="9"
					font-family="JetBrains Mono, monospace"
				>
					DEX SEAL ({targetEth.toFixed(0)} ETH)
				</text>

				<!-- Current progress marker -->
				<circle
					cx={curveGeometry.curX}
					cy={curveGeometry.curY}
					r="9"
					fill="#10B981"
					fill-opacity="0.2"
				/>
				<circle cx={curveGeometry.curX} cy={curveGeometry.curY} r="4.5" fill="#10B981" />

				<!-- X axis labels -->
				<text
					x={PAD_L}
					y={SVG_H - 8}
					fill="currentColor"
					fill-opacity="0.55"
					font-size="9"
					font-family="JetBrains Mono, monospace"
				>
					0 ETH
				</text>
				<text
					x={PAD_L + PLOT_W / 2}
					y={SVG_H - 8}
					text-anchor="middle"
					fill="currentColor"
					fill-opacity="0.55"
					font-size="9"
					font-family="JetBrains Mono, monospace"
				>
					{(targetEth / 2).toFixed(0)} ETH ({(progressRatio * 100).toFixed(1)}% raised)
				</text>
				<text
					x={PAD_L + PLOT_W}
					y={SVG_H - 8}
					text-anchor="end"
					fill="currentColor"
					fill-opacity="0.55"
					font-size="9"
					font-family="JetBrains Mono, monospace"
				>
					{targetEth.toFixed(0)} ETH
				</text>
			</svg>
		{:else if tradeStats.points.length === 0}
			<div class="flex h-52 flex-col items-center justify-center px-4 text-center">
				<div class="font-mono text-xs font-semibold text-base-content/75">
					No Indexed Trades Yet
				</div>
				<p class="mt-1 max-w-sm text-xs text-base-content/55">
					Spot execution prices appear here automatically once bonding curve buys or sells are
					indexed.
				</p>
			</div>
		{:else}
			<svg
				viewBox="0 0 {SVG_W} {SVG_H}"
				class="h-52 w-full overflow-visible"
				role="img"
				aria-label="Indexed trade spot price history for {symbol} across {tradeStats.points.length} trades"
			>
				<title>Indexed trade spot price history for {symbol}</title>
				{#each tradeGridLines as row (row.step)}
					<line
						x1={PAD_L}
						y1={row.y}
						x2={PAD_L + PLOT_W}
						y2={row.y}
						stroke="currentColor"
						stroke-opacity="0.1"
						stroke-dasharray="3 4"
					/>
					<text
						x={PAD_L - 8}
						y={row.y + 3}
						text-anchor="end"
						fill="currentColor"
						fill-opacity="0.55"
						font-size="9"
						font-family="JetBrains Mono, monospace"
					>
						{row.label}
					</text>
				{/each}

				{#if tradeStats.points.length > 1}
					<path
						d={tradeStats.linePath}
						fill="none"
						stroke="#10B981"
						stroke-width="2"
						stroke-linejoin="round"
					/>
				{/if}

				{#each tradeStats.points as pt (pt.idx)}
					<circle
						cx={pt.x}
						cy={pt.y}
						r={hoveredIdx === pt.idx ? 6 : 4}
						fill={pt.trade.side === 'buy' ? '#10B981' : '#EF4444'}
						stroke="#0B0F14"
						stroke-width="1.5"
						role="button"
						tabindex="0"
						aria-label="{pt.trade.side.toUpperCase()} {formatEth(pt.trade.eth_amount, 4)} ETH at {formatPricePerM(pt.pricePerM)} ETH per 1M {symbol}"
						onmouseenter={() => (hoveredIdx = pt.idx)}
						onmouseleave={() => (hoveredIdx = null)}
						onfocus={() => (hoveredIdx = pt.idx)}
						onblur={() => (hoveredIdx = null)}
					/>
				{/each}

				<text
					x={PAD_L}
					y={SVG_H - 8}
					fill="currentColor"
					fill-opacity="0.55"
					font-size="9"
					font-family="JetBrains Mono, monospace"
				>
					Oldest (#{tradeStats.points[0]?.trade.block_number})
				</text>
				<text
					x={PAD_L + PLOT_W}
					y={SVG_H - 8}
					text-anchor="end"
					fill="currentColor"
					fill-opacity="0.55"
					font-size="9"
					font-family="JetBrains Mono, monospace"
				>
					Latest (#{tradeStats.latest?.trade.block_number})
				</text>
			</svg>

			{#if activeTradePoint}
				<div
					class="mt-1 flex flex-wrap items-center justify-between gap-2 border-t border-base-300/70 px-2 pt-2 font-mono text-[11px] text-base-content/75"
				>
					<span>
						<span class={activeTradePoint.trade.side === 'buy' ? 'text-primary' : 'text-error'}>
							{activeTradePoint.trade.side.toUpperCase()}
						</span>
						{formatEth(activeTradePoint.trade.eth_amount, 4)} ETH / {formatToken(activeTradePoint.trade.token_amount)}
						{symbol}
					</span>
					<span>
						{formatPricePerM(activeTradePoint.pricePerM)} ETH per 1M {symbol} (Block #{activeTradePoint.trade.block_number})
					</span>
				</div>
			{/if}
		{/if}
	</div>
</section>
