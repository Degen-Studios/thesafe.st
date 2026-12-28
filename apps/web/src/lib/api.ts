// apps/web/src/lib/api.ts
const DEFAULT_STAGING_API_URL = 'https://api.thesafe.st';

function resolveApiBaseUrl(): string {
	const env = (import.meta as ImportMeta & { env?: Record<string, string | undefined> }).env;
	const configured = env?.PUBLIC_API_URL?.trim();
	if (configured) return configured.replace(/\/$/, '');
	if (env?.DEV) return 'http://127.0.0.1:8080';
	if (typeof window !== 'undefined') {
		const host = window.location.hostname;
		if (host === 'localhost' || host === '127.0.0.1') {
			return 'http://127.0.0.1:8080';
		}
	}
	return DEFAULT_STAGING_API_URL;
}

export const API_BASE_URL: string = resolveApiBaseUrl();

export interface IndexerHealthView {
	chainId: number;
	name: string;
	headBlock: number;
	lastIndexedBlock: number;
	lagBlocks: number;
	lastPollUnix: number;
	lastSuccessUnix?: number | null;
	stale: boolean;
	lastError?: string | null;
}

export interface HealthResponse {
	status: string;
	service: string;
	version: string;
	database: string;
	chainsLoaded: number;
	sseSubscribers: number;
	sseConnections?: number;
	cacheEntries?: number;
	indexerHealth?: IndexerHealthView[];
}

export interface ChainSummary {
	chainId: number;
	name: string;
	explorerUrl: string;
	deployed: boolean;
	v4Enabled: boolean;
	v2Enabled: boolean;
	openingPerBlockCapBps: number | null;
	tokenFactory: string | null;
	siblingRegistry: string | null;
	safeSuperHook: string | null;
	deployedAtBlock: number | null;
	lastIndexedBlock: number | null;
}

export interface LaunchRow {
	chain_id: number;
	launch_id: string;
	token: string;
	name: string;
	symbol: string;
	curve: string;
	lp_adapter: string;
	fdc: string;
	treasury: string;
	boost_vault: string;
	governor: string;
	deployer: string;
	venue: number;
	preset: number;
	lockup_period: number;
	buy_creator_fee_bps: number;
	sell_creator_fee_bps: number;
	graduated: boolean;
	graduated_at: number | null;
	v4_pool_id: string | null;
	v2_pair: string | null;
	eth_raised: string;
	volume_eth: string;
	trade_count: number;
	deployed_block: number;
	deployed_timestamp: number;
}

export interface SafetyVerification {
	classification: string;
	registeredInSiblingRegistry: boolean;
	fixedSupplyVerified: boolean;
	totalSupply: string;
	lpSealed: boolean;
	sealedPositionId: string | null;
	zeroAdminFactory: boolean;
	whaleWallBps: number;
	maxPriceImpactBps: number;
	t2CircuitBreakerActive: boolean;
	t2PausedUntil: string;
	tradingNeverPaused: boolean;
	/** SiblingRegistry that holds this launch's record (from the matched protocol manifest). */
	siblingRegistry?: string | null;
	/** TokenFactory that launched this token (from the matched protocol manifest). */
	tokenFactory?: string | null;
}

export interface CtoProposalSummary {
	id: number;
	candidate: string;
	snapshotTs: string;
	voteEndsAt: string;
	expiresAt: string;
	forVotes: string;
	againstVotes: string;
	executed: boolean;
	status: 'active' | 'executable' | 'executed' | 'expired' | 'superseded' | 'defeated' | string;
}

export interface LiveSuiteTelemetry {
	ethRaised: string;
	graduationTarget: string;
	virtualEthReserve: string;
	virtualTokenReserve: string;
	graduated: boolean;
	fdcCreatorFeeWindowBps: string;
	fdcCreatorEthBalance: string;
	fdcPolEthBalance: string;
	fdcPolTokenBalance: string;
	fdcPendingCreatorTokens?: string;
	treasuryBalance: string;
	treasuryLastActionTs: string;
	boostHolderPool: string;
	boostCreatorPool: string;
	boostActiveQuarter: string;
	boostActiveCreatorBps: string;
	boostQuarterUpdates: string;
	boostVeteranPaused: boolean;
	ctoCurrentOwner: string;
	ctoPayoutAddress: string;
	ctoPendingPayoutAddress: string;
	ctoPendingPayoutExecuteAfter: string;
	ctoProposalCount: string;
	ctoLastTakeoverTs?: string;
	chainTimestamp?: string;
	ctoProposals?: CtoProposalSummary[];
}

export interface ExternalSiblingRow {
	chain_id: number;
	launch_id: string;
	external_chain_id: number;
	external_mint: string;
	tx_hash: string;
	block_number: number;
}

export interface LaunchDetailResponse {
	launch: LaunchRow;
	externalSiblings: ExternalSiblingRow[];
	safety: SafetyVerification | null;
	live: LiveSuiteTelemetry | null;
}

export interface BoostCohortView {
	epochId: number;
	cohortBalance: string;
	windowStart: string;
	windowEnd: string;
	committed: boolean;
	claimed: boolean;
	forfeited: boolean;
}

export interface WalletPositionResponse {
	chainId: number;
	token: string;
	address: string;
	totalBalance: string;
	freeBalance: string;
	sellableBalance: string;
	lockedBalance: string;
	unlockedPercentBps: number;
	activeBucketCount: string;
	lockupPeriodSeconds: string;
	tenureSeconds: string;
	rampDiscountBps: number;
	ctoMinAgeMet: boolean;
	twab14d: string;
	chainTimestamp?: string;
	pendingCurvePayout?: string;
	pendingDexPayout?: string;
	dexPayoutContract?: string | null;
	cohorts: BoostCohortView[];
}

export interface TradeRow {
	id: number;
	chain_id: number;
	token: string;
	side: 'buy' | 'sell';
	trader: string;
	eth_amount: string;
	token_amount: string;
	impact_bps: number;
	tx_hash: string;
	log_index: number;
	block_number: number;
	block_timestamp: number;
}

export interface ProtocolEventRow {
	id: number;
	chain_id: number;
	token: string;
	source?: string;
	event_type: string;
	actor?: string | null;
	proposal_id?: number | null;
	epoch_or_quarter?: number | null;
	amount?: string | null;
	payload: Record<string, unknown>;
	tx_hash: string;
	log_index: number;
	block_number: number;
	block_timestamp: number;
}

export interface StreamEvent {
	eventType: string;
	chainId: number;
	token?: string;
	txHash?: string;
	blockNumber: number;
	payload: Record<string, unknown>;
}

export interface RegistryProof {
	siblingRegistry: string;
	tokenFactory: string;
	hookBound: boolean;
	zeroAdminFactory: boolean;
	appendOnly: boolean;
}

export interface VerifiedLaunchSuite {
	token: string;
	name: string;
	symbol: string;
	deployer: string;
	venue: string;
	preset: string;
	curve: string;
	lpAdapter: string;
	feeDisbursement: string;
	treasury: string;
	boostVault: string;
	governor: string;
	deployedAtTimestamp: number;
}

export interface OnChainInvariants {
	registeredInSiblingRegistry: boolean;
	fixedSupplyVerified: boolean;
	initialSupply: string;
	currentTotalSupply: string;
	whaleWallBps: number;
	openingWalletCapBps: number;
	openingPerBlockCapBps: number;
	maxPriceImpactBps: number;
	lockupPeriodSeconds: number;
	buyCreatorFeeBps: number;
	sellCreatorFeeBps: number;
	buysNeverClosed: boolean;
	graduated: boolean;
	ethRaised: string;
	graduationTarget: string;
	lpSealed: boolean;
	sealedPositionId: string | null;
	t2CircuitBreakerActive: boolean;
	t2PausedUntil: number;
	currentOwner: string;
	creatorPayoutAddress: string;
}

export interface SiblingCheck {
	chainId: number;
	chainName: string;
	explorerUrl: string;
	verified: boolean;
	address: string;
}

export interface ChainVerifyResponse {
	verified: boolean;
	classification: 'verified_sibling' | 'unofficial' | 'chain_not_deployed' | 'rpc_unavailable' | string;
	source: string;
	chainId: number;
	chainName: string;
	explorerUrl: string;
	address: string;
	blockNumber?: number;
	chainTimestamp?: number;
	verifiedAtUnix: number;
	registry?: RegistryProof;
	launch?: VerifiedLaunchSuite;
	invariants?: OnChainInvariants;
	siblings: SiblingCheck[];
	message: string;
	compliance: string;
}

export interface CrossChainVerifyResponse {
	address: string;
	verifiedOnAnyChain: boolean;
	verifiedChains: number[];
	source: string;
	verifiedAtUnix: number;
	compliance: string;
	results: ChainVerifyResponse[];
}

export interface CreatorUpdateView {
	chainId: number;
	token: string;
	quarterIndex: number;
	updateHash: string;
	author: string | null;
	title: string | null;
	body: string | null;
	channelPlatform: string | null;
	channelUrl: string | null;
	handleCommitment: string | null;
	privacyMode: boolean;
	publishedAtUnix: number;
	onChainAnchored: boolean;
	txHash: string | null;
	blockNumber: number | null;
	hasOffchainMetadata: boolean;
}

export interface PublishCreatorUpdatePayload {
	quarterIndex: number;
	publishedAtUnix: number;
	title: string;
	body: string;
	channelPlatform: string;
	channelUrl: string;
	handleCommitment: string;
	privacyMode: boolean;
	author: string;
	signature: string;
	txHash?: string | null;
}

export interface PublishCreatorUpdateResponse {
	updateHash: string;
	canonicalJson: string;
	author: string;
	verified: boolean;
}

export interface TokenMetadataView {
	chainId: number;
	token: string;
	hasLogo: boolean;
	logoUrl: string | null;
	logoSha256: string | null;
	website: string | null;
	xUrl: string | null;
	telegramUrl: string | null;
	discordUrl: string | null;
	farcasterUrl: string | null;
	githubUrl: string | null;
	description: string | null;
	published: boolean;
	updatedAt: string | null;
}

export interface UpsertTokenMetadataPayload {
	author: string;
	signature: string;
	logoBase64?: string | null;
	website?: string;
	xUrl?: string;
	telegramUrl?: string;
	discordUrl?: string;
	farcasterUrl?: string;
	githubUrl?: string;
	description?: string;
}

export interface UpsertTokenMetadataResponse {
	chainId: number;
	token: string;
	published: boolean;
	hasLogo: boolean;
	logoUrl: string | null;
	logoSha256: string | null;
}

export interface UnlockAlertStatus {
	chainId: number;
	token: string;
	wallet: string;
	optedIn: boolean;
	xmtpSenderAddress: string | null;
	xmtpConfigured: boolean;
	lastNotifiedWei: string;
	lastNotifiedAt: string | null;
	updatedAt: string | null;
}

async function fetchJson<T>(path: string): Promise<T> {
	const resp = await fetch(`${API_BASE_URL}${path}`, {
		headers: { Accept: 'application/json' }
	});
	if (!resp.ok) {
		let msg = resp.statusText;
		try {
			const body = (await resp.json()) as { error?: string };
			if (body.error) msg = body.error;
		} catch {
			// Fallback to statusText.
		}
		throw new Error(`${resp.status}: ${msg}`);
	}
	return (await resp.json()) as T;
}

export function getHealth(): Promise<HealthResponse> {
	return fetchJson<HealthResponse>('/health');
}

export async function getChains(): Promise<ChainSummary[]> {
	const data = await fetchJson<{ chains: ChainSummary[] }>('/api/v1/chains');
	return data.chains;
}

export async function getLaunches(params?: {
	chainId?: number;
	venue?: number;
	graduated?: boolean;
	sort?: 'recent' | 'volume';
	limit?: number;
}): Promise<LaunchRow[]> {
	const qs = new URLSearchParams();
	if (params?.chainId !== undefined) qs.set('chain_id', String(params.chainId));
	if (params?.venue !== undefined) qs.set('venue', String(params.venue));
	if (params?.graduated !== undefined) qs.set('graduated', String(params.graduated));
	if (params?.sort) qs.set('sort', params.sort);
	if (params?.limit) qs.set('limit', String(params.limit));
	const suffix = qs.toString() ? `?${qs.toString()}` : '';
	const data = await fetchJson<{ launches: LaunchRow[] }>(`/api/v1/launches${suffix}`);
	return data.launches;
}

export function getLaunchDetail(chainId: number, token: string): Promise<LaunchDetailResponse> {
	return fetchJson<LaunchDetailResponse>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}`
	);
}

export function getWalletPosition(
	chainId: number,
	token: string,
	address: string
): Promise<WalletPositionResponse> {
	return fetchJson<WalletPositionResponse>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/wallet/${encodeURIComponent(address)}`
	);
}

export async function getLaunchTrades(
	chainId: number,
	token: string,
	limitOrOpts?: number | { limit?: number; trader?: string; side?: 'buy' | 'sell' }
): Promise<TradeRow[]> {
	const opts = typeof limitOrOpts === 'number' ? { limit: limitOrOpts } : (limitOrOpts ?? {});
	const qs = new URLSearchParams();
	if (opts.limit) qs.set('limit', String(opts.limit));
	if (opts.trader) qs.set('trader', opts.trader);
	if (opts.side) qs.set('side', opts.side);
	const suffix = qs.toString() ? `?${qs.toString()}` : '';
	const data = await fetchJson<{ trades: TradeRow[] }>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/trades${suffix}`
	);
	return data.trades;
}

export async function getLaunchEvents(
	chainId: number,
	token: string,
	category: 'liquidity' | 'boost' | 'governance'
): Promise<ProtocolEventRow[]> {
	const data = await fetchJson<{ events: ProtocolEventRow[] }>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/${category}`
	);
	return data.events;
}

export function verifyTokenOnChain(
	chainId: number,
	address: string
): Promise<ChainVerifyResponse> {
	return fetchJson<ChainVerifyResponse>(
		`/api/v1/verify/${chainId}/${encodeURIComponent(address)}`
	);
}

export function verifyTokenAcrossChains(address: string): Promise<CrossChainVerifyResponse> {
	return fetchJson<CrossChainVerifyResponse>(`/api/v1/verify/${encodeURIComponent(address)}`);
}

export async function getCreatorUpdates(
	chainId: number,
	token: string
): Promise<CreatorUpdateView[]> {
	const data = await fetchJson<{ updates: CreatorUpdateView[] }>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/updates`
	);
	return data.updates;
}

export async function publishCreatorUpdate(
	chainId: number,
	token: string,
	payload: PublishCreatorUpdatePayload
): Promise<PublishCreatorUpdateResponse> {
	const resp = await fetch(
		`${API_BASE_URL}/api/v1/launches/${chainId}/${encodeURIComponent(token)}/updates`,
		{
			method: 'POST',
			headers: {
				'Content-Type': 'application/json',
				Accept: 'application/json'
			},
			body: JSON.stringify(payload)
		}
	);
	if (!resp.ok) {
		let msg = resp.statusText;
		try {
			const body = (await resp.json()) as { error?: string };
			if (body.error) msg = body.error;
		} catch {
			// Fallback to statusText.
		}
		throw new Error(`${resp.status}: ${msg}`);
	}
	return (await resp.json()) as PublishCreatorUpdateResponse;
}

async function postJson<T>(path: string, body: unknown): Promise<T> {
	const resp = await fetch(`${API_BASE_URL}${path}`, {
		method: 'POST',
		headers: {
			'Content-Type': 'application/json',
			Accept: 'application/json'
		},
		body: JSON.stringify(body)
	});
	if (!resp.ok) {
		let msg = resp.statusText;
		try {
			const errorBody = (await resp.json()) as { error?: string };
			if (errorBody.error) msg = errorBody.error;
		} catch {
			// Fallback to statusText.
		}
		throw new Error(`${resp.status}: ${msg}`);
	}
	return (await resp.json()) as T;
}

/** Direct URL for a published 256x256 token logo PNG served by the API. */
export function tokenLogoUrl(chainId: number, token: string): string {
	return `${API_BASE_URL}/api/v1/logos/${chainId}/${encodeURIComponent(token.toLowerCase())}.png`;
}

/** Direct URL for the aggregated Uniswap-standard tokenlist JSON across all launches. */
export function tokenlistUrl(): string {
	return `${API_BASE_URL}/api/v1/tokenlist.json`;
}

export function getTokenMetadata(chainId: number, token: string): Promise<TokenMetadataView> {
	return fetchJson<TokenMetadataView>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/metadata`
	);
}

export function uploadTokenMetadata(
	chainId: number,
	token: string,
	payload: UpsertTokenMetadataPayload
): Promise<UpsertTokenMetadataResponse> {
	return postJson<UpsertTokenMetadataResponse>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/metadata`,
		payload
	);
}

export function getUnlockAlertStatus(
	chainId: number,
	token: string,
	wallet: string
): Promise<UnlockAlertStatus> {
	return fetchJson<UnlockAlertStatus>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/alerts/${encodeURIComponent(wallet)}`
	);
}

export function setUnlockAlertPreference(
	chainId: number,
	token: string,
	wallet: string,
	payload: { action: 'opt_in' | 'opt_out'; timestamp: number; signature: string }
): Promise<UnlockAlertStatus> {
	return postJson<UnlockAlertStatus>(
		`/api/v1/launches/${chainId}/${encodeURIComponent(token)}/alerts/${encodeURIComponent(wallet)}`,
		payload
	);
}

const SSE_EVENT_TYPES = [
	'launch_registered',
	'pool_registered',
	'trade',
	'graduated',
	'PositionSealed',
	'PairSealed',
	'EscrowedFeesClaimed',
	'FeesCollected',
	'SealedLiquidityAdded',
	'PolFromTreasury',
	'GraduationRecorded',
	'TreasuryActionExecuted',
	'CircuitBreakerLatched',
	'HolderBoostCommitted',
	'HolderBoostRevealed',
	'CohortForfeited',
	'EpochSwept',
	'CreatorUpdatePosted',
	'CreatorBonusVested',
	'ProposalCreated',
	'VoteCast',
	'ProposalExecuted',
	'PayoutUpdateQueued',
	'PayoutUpdateExecuted'
] as const;

export function subscribeEvents(
	onEvent: (event: StreamEvent) => void,
	onStatus?: (connected: boolean) => void
): () => void {
	const source = new EventSource(`${API_BASE_URL}/api/v1/events/stream`);

	source.onopen = () => onStatus?.(true);
	source.onerror = () => onStatus?.(false);

	const handle = (msg: MessageEvent<string>) => {
		try {
			onEvent(JSON.parse(msg.data) as StreamEvent);
		} catch {
			// Ignore malformed frames.
		}
	};

	source.onmessage = handle;
	for (const eventType of SSE_EVENT_TYPES) {
		source.addEventListener(eventType, handle as EventListener);
	}

	return () => {
		source.close();
		onStatus?.(false);
	};
}
