// apps/web/tests/e2e/app.spec.ts
import { expect, test, type Page } from '@playwright/test';
import { encodeErrorResult } from 'viem';

import { ABIS } from '../../src/lib/protocol/abis.ts';
import { AUDIT_BUNDLE_META } from '../../src/lib/whitepaper/auditMeta.ts';

const MOCK_WALLET = '0x1111111111111111111111111111111111111111';
const PREGRAD_TOKEN = '0x2222222222222222222222222222222222222222';
const GRAD_TOKEN = '0x3333333333333333333333333333333333333333';
const ZERO_ADDR = '0x0000000000000000000000000000000000000000';

const NOW_SEC = Math.floor(Date.now() / 1000);

const PREGRAD_LAUNCH = {
	chain_id: 84532,
	launch_id: '0x' + 'aa'.repeat(32),
	token: PREGRAD_TOKEN,
	name: 'Vault Guardian',
	symbol: 'VGRD',
	curve: '0x2222222222222222222222222222222222222201',
	lp_adapter: '0x2222222222222222222222222222222222222202',
	fdc: '0x2222222222222222222222222222222222222203',
	treasury: '0x2222222222222222222222222222222222222204',
	boost_vault: '0x2222222222222222222222222222222222222205',
	governor: '0x2222222222222222222222222222222222222206',
	deployer: MOCK_WALLET,
	venue: 0,
	preset: 1,
	lockup_period: 7 * 86_400,
	buy_creator_fee_bps: 100,
	sell_creator_fee_bps: 100,
	graduated: false,
	graduated_at: null,
	v4_pool_id: null,
	v2_pair: null,
	eth_raised: '4200000000000000000',
	volume_eth: '5100000000000000000',
	trade_count: 2,
	deployed_block: 76_495_100,
	deployed_timestamp: NOW_SEC - 300
};

const GRAD_LAUNCH = {
	...PREGRAD_LAUNCH,
	launch_id: '0x' + 'bb'.repeat(32),
	token: GRAD_TOKEN,
	name: 'Sealed Aegis',
	symbol: 'AEGS',
	curve: '0x3333333333333333333333333333333333333301',
	lp_adapter: '0x3333333333333333333333333333333333333302',
	fdc: '0x3333333333333333333333333333333333333303',
	treasury: '0x3333333333333333333333333333333333333304',
	boost_vault: '0x3333333333333333333333333333333333333305',
	governor: '0x3333333333333333333333333333333333333306',
	preset: 0,
	graduated: true,
	graduated_at: NOW_SEC - 7200,
	v4_pool_id: '0x' + 'cc'.repeat(32),
	eth_raised: '6000000000000000000',
	volume_eth: '9500000000000000000',
	trade_count: 14,
	deployed_timestamp: NOW_SEC - 20 * 86_400
};

async function installMockApiAndWallet(
	page: Page,
	opts?: { simulateRevertHex?: string; walletChainHex?: string }
) {
	await page.addInitScript(
		({ account, revertHex, walletChainHex }) => {
			let connected = false;
			let currentChainHex = walletChainHex;
			const listeners = new Map<string, Set<(...args: unknown[]) => void>>();

			const provider = {
				isMetaMask: true,
				async request({ method, params }: { method: string; params?: unknown[] }) {
					if (method === 'eth_requestAccounts') {
						connected = true;
						return [account];
					}
					if (method === 'eth_accounts') {
						return connected ? [account] : [];
					}
					if (method === 'eth_chainId') return currentChainHex;
					if (method === 'wallet_switchEthereumChain') {
						const target = (params?.[0] as { chainId?: string } | undefined)?.chainId;
						if (target) currentChainHex = target;
						return null;
					}
					if (method === 'eth_call' && revertHex) {
						const err = new Error('execution reverted') as Error & { data?: string };
						err.data = revertHex;
						throw err;
					}
					return '0x0';
				},
				on(event: string, cb: (...args: unknown[]) => void) {
					if (!listeners.has(event)) listeners.set(event, new Set());
					listeners.get(event)!.add(cb);
				},
				removeListener(event: string, cb: (...args: unknown[]) => void) {
					listeners.get(event)?.delete(cb);
				}
			};

			(window as unknown as { ethereum?: unknown }).ethereum = provider;
			(window as unknown as { __mockEmitChainChanged?: (hex: string) => void }).__mockEmitChainChanged = (hex: string) => {
				currentChainHex = hex;
				for (const cb of listeners.get('chainChanged') ?? []) cb(hex);
			};
			window.addEventListener('eip6963:requestProvider', () => {
				window.dispatchEvent(
					new CustomEvent('eip6963:announceProvider', {
						detail: Object.freeze({
							info: {
								uuid: '00000000-0000-4000-8000-000000000001',
								name: 'Mock MetaMask',
								icon: 'data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg"/>',
								rdns: 'io.metamask.mock'
							},
							provider
						})
					})
				);
			});
		},
		{ account: MOCK_WALLET, revertHex: opts?.simulateRevertHex ?? null, walletChainHex: opts?.walletChainHex ?? '0x14a34' }
	);

	// Intercept JSON-RPC calls when testing simulated reverts on curve.buy().
	if (opts?.simulateRevertHex) {
		await page.route('https://sepolia.base.org/**', async (route) => {
			const req = route.request();
			const payload = req.postDataJSON() as { id?: number; method?: string } | undefined;
			if (payload?.method === 'eth_call') {
				return route.fulfill({
					status: 200,
					contentType: 'application/json',
					body: JSON.stringify({
						jsonrpc: '2.0',
						id: payload.id ?? 1,
						error: { code: 3, message: 'execution reverted', data: opts.simulateRevertHex }
					})
				});
			}
			return route.fulfill({
				status: 200,
				contentType: 'application/json',
				body: JSON.stringify({ jsonrpc: '2.0', id: payload?.id ?? 1, result: '0x14a34' })
			});
		});
	}

	await page.route('**/api/v1/events/stream', (route) =>
		route.fulfill({
			status: 200,
			headers: {
				'content-type': 'text/event-stream',
				'cache-control': 'no-cache'
			},
			body: ': keep-alive\n\n'
		})
	);

	await page.route('**/health', (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				status: 'ok',
				service: 'safest-api',
				version: '0.1.0',
				database: 'connected',
				chainsLoaded: 1,
				sseSubscribers: 1,
				sseConnections: 1,
				cacheEntries: 2,
				indexerHealth: [
					{
						chainId: 84532,
						name: 'Base Sepolia',
						headBlock: 76_495_500,
						lastIndexedBlock: 76_495_498,
						lagBlocks: 2,
						lastPollUnix: NOW_SEC,
						lastSuccessUnix: NOW_SEC,
						stale: false
					}
				]
			})
		})
	);

	await page.route('**/api/v1/chains', (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				chains: [
					{
						chainId: 84532,
						name: 'Base Sepolia',
						explorerUrl: 'https://sepolia.basescan.org',
						deployed: true,
						v4Enabled: true,
						v2Enabled: false,
						openingPerBlockCapBps: 50,
						tokenFactory: '0x5a01D9602F6387f870D19af430e1CB9faA013048',
						siblingRegistry: '0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151',
						safeSuperHook: '0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC',
						deployedAtBlock: 76_494_946,
						lastIndexedBlock: 76_495_498
					}
				]
			})
		})
	);

	await page.route(/\/api\/v1\/launches(\?.*)?$/, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				launches: [PREGRAD_LAUNCH, GRAD_LAUNCH],
				count: 2
			})
		})
	);

	await page.route(`**/api/v1/launches/84532/${PREGRAD_TOKEN}`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				launch: PREGRAD_LAUNCH,
				externalSiblings: [],
				safety: {
					classification: 'rug_resistant_verified',
					registeredInSiblingRegistry: true,
					fixedSupplyVerified: true,
					totalSupply: '998500000000000000000000000',
					lpSealed: false,
					sealedPositionId: null,
					zeroAdminFactory: true,
					whaleWallBps: 100,
					maxPriceImpactBps: 300,
					t2CircuitBreakerActive: false,
					t2PausedUntil: '0',
					tradingNeverPaused: true
				},
				live: {
					ethRaised: '4200000000000000000',
					graduationTarget: '12000000000000000000',
					virtualEthReserve: '7200000000000000000',
					virtualTokenReserve: '416666666000000000000000000',
					graduated: false,
					fdcCreatorFeeWindowBps: '10000',
					fdcCreatorEthBalance: '42000000000000000',
					fdcPolEthBalance: '12600000000000000',
					fdcPolTokenBalance: '0',
					fdcPendingCreatorTokens: '0',
					treasuryBalance: '2100000000000000',
					treasuryLastActionTs: '0',
					boostHolderPool: '4200000000000000',
					boostCreatorPool: '0',
					boostActiveQuarter: '0',
					boostActiveCreatorBps: '0',
					boostQuarterUpdates: '1',
					boostVeteranPaused: false,
					ctoCurrentOwner: MOCK_WALLET,
					ctoPayoutAddress: MOCK_WALLET,
					ctoPendingPayoutAddress: ZERO_ADDR,
					ctoPendingPayoutExecuteAfter: '0',
					ctoProposalCount: '0',
					ctoLastTakeoverTs: '0',
					chainTimestamp: String(NOW_SEC),
					ctoProposals: []
				}
			})
		})
	);

	await page.route(`**/api/v1/launches/84532/${GRAD_TOKEN}`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				launch: GRAD_LAUNCH,
				externalSiblings: [],
				safety: {
					classification: 'rug_resistant_verified',
					registeredInSiblingRegistry: true,
					fixedSupplyVerified: true,
					totalSupply: '991000000000000000000000000',
					lpSealed: true,
					sealedPositionId: '98765',
					zeroAdminFactory: true,
					whaleWallBps: 100,
					maxPriceImpactBps: 300,
					t2CircuitBreakerActive: false,
					t2PausedUntil: '0',
					tradingNeverPaused: true
				},
				live: {
					ethRaised: '6000000000000000000',
					graduationTarget: '6000000000000000000',
					virtualEthReserve: '7500000000000000000',
					virtualTokenReserve: '200000000000000000000000000',
					graduated: true,
					fdcCreatorFeeWindowBps: '10000',
					fdcCreatorEthBalance: '150000000000000000',
					fdcPolEthBalance: '90000000000000000',
					fdcPolTokenBalance: '0',
					fdcPendingCreatorTokens: '125000000000000000000000',
					treasuryBalance: '80000000000000000',
					treasuryLastActionTs: String(NOW_SEC - 3600),
					boostHolderPool: '60000000000000000',
					boostCreatorPool: '25000000000000000',
					boostActiveQuarter: '0',
					boostActiveCreatorBps: '100',
					boostQuarterUpdates: '3',
					boostVeteranPaused: false,
					ctoCurrentOwner: MOCK_WALLET,
					ctoPayoutAddress: MOCK_WALLET,
					ctoPendingPayoutAddress: ZERO_ADDR,
					ctoPendingPayoutExecuteAfter: '0',
					ctoProposalCount: '3',
					ctoLastTakeoverTs: '0',
					chainTimestamp: String(NOW_SEC),
					ctoProposals: [
						{
							id: 3,
							candidate: '0x4444444444444444444444444444444444444444',
							snapshotTs: String(NOW_SEC - 86_400),
							voteEndsAt: String(NOW_SEC + 6 * 86_400),
							expiresAt: String(NOW_SEC + 13 * 86_400),
							forVotes: '5000000000000000000000000',
							againstVotes: '1000000000000000000000000',
							executed: false,
							status: 'active'
						},
						{
							id: 2,
							candidate: '0x5555555555555555555555555555555555555555',
							snapshotTs: String(NOW_SEC - 9 * 86_400),
							voteEndsAt: String(NOW_SEC - 2 * 86_400),
							expiresAt: String(NOW_SEC + 5 * 86_400),
							forVotes: '180000000000000000000000000',
							againstVotes: '5000000000000000000000000',
							executed: false,
							status: 'executable'
						},
						{
							id: 1,
							candidate: '0x6666666666666666666666666666666666666666',
							snapshotTs: String(NOW_SEC - 20 * 86_400),
							voteEndsAt: String(NOW_SEC - 13 * 86_400),
							expiresAt: String(NOW_SEC - 6 * 86_400),
							forVotes: '120000000000000000000000000',
							againstVotes: '10000000000000000000000000',
							executed: false,
							status: 'expired'
						}
					]
				}
			})
		})
	);

	await page.route('**/api/v1/launches/84532/*/trades', (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				trades: [
					{
						id: 2,
						chain_id: 84532,
						token: PREGRAD_TOKEN,
						side: 'buy',
						trader: MOCK_WALLET,
						eth_amount: '50000000000000000',
						token_amount: '15000000000000000000000000',
						impact_bps: 120,
						tx_hash: '0x' + '12'.repeat(32),
						log_index: 1,
						block_number: 76_495_200,
						block_timestamp: NOW_SEC - 120
					},
					{
						id: 1,
						chain_id: 84532,
						token: PREGRAD_TOKEN,
						side: 'sell',
						trader: MOCK_WALLET,
						eth_amount: '18000000000000000',
						token_amount: '5000000000000000000000000',
						impact_bps: 45,
						tx_hash: '0x' + '34'.repeat(32),
						log_index: 2,
						block_number: 76_495_260,
						block_timestamp: NOW_SEC - 60
					}
				]
			})
		})
	);

	await page.route(/\/api\/v1\/launches\/84532\/[^/]+\/(liquidity|boost|governance)$/, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({ events: [] })
		})
	);

	await page.route(`**/api/v1/launches/84532/${PREGRAD_TOKEN}/updates`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({ updates: [] })
		})
	);

	await page.route(`**/api/v1/launches/84532/${GRAD_TOKEN}/updates`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				updates: [
					{
						updateHash: '0x' + 'ab'.repeat(32),
						quarterIndex: 0,
						author: MOCK_WALLET,
						title: 'Q0 Sealed Liquidity & Verifier Launch',
						body: 'Graduated to Uniswap V4 sealed NFT custody and published on-chain verifier proofs.',
						channelPlatform: 'x',
						channelUrl: 'https://x.com/thesafest/status/1234567890',
						handleCommitment: null,
						privacyMode: false,
						publishedAtUnix: NOW_SEC - 1800,
						onChainAnchored: true,
						txHash: '0x' + 'ee'.repeat(32),
						blockNumber: 76_495_400,
						hasOffchainMetadata: true
					}
				]
			})
		})
	);

	await page.route(`**/api/v1/launches/84532/${PREGRAD_TOKEN}/wallet/*`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				chainId: 84532,
				token: PREGRAD_TOKEN,
				address: MOCK_WALLET,
				totalBalance: '5000000000000000000000000',
				freeBalance: '2000000000000000000000000',
				sellableBalance: '2500000000000000000000000',
				lockedBalance: '2500000000000000000000000',
				unlockedPercentBps: 5000,
				activeBucketCount: '2',
				lockupPeriodSeconds: String(7 * 86_400),
				tenureSeconds: String(15 * 86_400),
				rampDiscountBps: 5000,
				ctoMinAgeMet: true,
				twab14d: '4500000000000000000000000',
				chainTimestamp: String(NOW_SEC),
				pendingCurvePayout: '0',
				pendingDexPayout: '0',
				dexPayoutContract: '0x87aa018d5d7ababca7a98334e58a72c7c54b70cc',
				cohorts: [
					{
						epochId: 0,
						cohortBalance: '5000000000000000000000000',
						windowStart: String(NOW_SEC - 3600),
						windowEnd: String(NOW_SEC + 47 * 3600),
						committed: false,
						claimed: false,
						forfeited: false
					}
				]
			})
		})
	);

	await page.route(`**/api/v1/launches/84532/${GRAD_TOKEN}/wallet/*`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({
				chainId: 84532,
				token: GRAD_TOKEN,
				address: MOCK_WALLET,
				totalBalance: '8000000000000000000000000',
				freeBalance: '8000000000000000000000000',
				sellableBalance: '8000000000000000000000000',
				lockedBalance: '0',
				unlockedPercentBps: 10000,
				activeBucketCount: '0',
				lockupPeriodSeconds: String(7 * 86_400),
				tenureSeconds: String(20 * 86_400),
				rampDiscountBps: 5000,
				ctoMinAgeMet: true,
				twab14d: '8000000000000000000000000',
				chainTimestamp: String(NOW_SEC),
				pendingCurvePayout: '12500000000000000',
				pendingDexPayout: '25000000000000000',
				dexPayoutContract: '0x87aa018d5d7ababca7a98334e58a72c7c54b70cc',
				cohorts: []
			})
		})
	);

	const verifiedChainPayload = {
		verified: true,
		classification: 'verified_sibling',
		source: 'on_chain_rpc_only',
		chainId: 8453,
		chainName: 'Base',
		explorerUrl: 'https://basescan.org',
		address: GRAD_TOKEN,
		blockNumber: 75_717_204,
		chainTimestamp: NOW_SEC,
		verifiedAtUnix: NOW_SEC,
		registry: {
			siblingRegistry: '0x936ef18c1b983689503d39d009cbd50f2b040c8a',
			tokenFactory: '0x26bcc26c65e62abade2b582d6dc03df43e096ea1',
			hookBound: true,
			zeroAdminFactory: true,
			appendOnly: true
		},
		launch: {
			token: GRAD_TOKEN,
			name: 'Sealed Aegis',
			symbol: 'AEGS',
			deployer: MOCK_WALLET,
			venue: 'UniswapV4',
			preset: 'Micro',
			curve: GRAD_LAUNCH.curve,
			lpAdapter: GRAD_LAUNCH.lp_adapter,
			feeDisbursement: GRAD_LAUNCH.fdc,
			treasury: GRAD_LAUNCH.treasury,
			boostVault: GRAD_LAUNCH.boost_vault,
			governor: GRAD_LAUNCH.governor,
			deployedAtTimestamp: GRAD_LAUNCH.deployed_timestamp
		},
		invariants: {
			registeredInSiblingRegistry: true,
			fixedSupplyVerified: true,
			initialSupply: '1000000000000000000000000000',
			currentTotalSupply: '991000000000000000000000000',
			whaleWallBps: 100,
			openingWalletCapBps: 50,
			openingPerBlockCapBps: 50,
			maxPriceImpactBps: 300,
			lockupPeriodSeconds: 7 * 86_400,
			buyCreatorFeeBps: 100,
			sellCreatorFeeBps: 100,
			buysNeverClosed: true,
			graduated: true,
			ethRaised: '6000000000000000000',
			graduationTarget: '6000000000000000000',
			lpSealed: true,
			sealedPositionId: '98765',
			t2CircuitBreakerActive: false,
			t2PausedUntil: 0,
			currentOwner: MOCK_WALLET,
			creatorPayoutAddress: MOCK_WALLET
		},
		siblings: [],
		message: 'Verified official SafeSuperToken suite registered in the immutable SiblingRegistry.',
		compliance:
			'Rug-resistant by verifiable on-chain design, never risk-free. Market, liquidity, and smart-contract risks remain.'
	};

	await page.route(`**/api/v1/verify/8453/${GRAD_TOKEN}`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			headers: {
				'access-control-allow-origin': '*',
				'cache-control': 'public, max-age=15'
			},
			body: JSON.stringify(verifiedChainPayload)
		})
	);

	await page.route('**/api/v1/verify/8453/0x000000000000000000000000000000000000dEaD', (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			headers: {
				'access-control-allow-origin': '*',
				'cache-control': 'public, max-age=15'
			},
			body: JSON.stringify({
				verified: false,
				classification: 'unofficial',
				source: 'on_chain_rpc_only',
				chainId: 8453,
				chainName: 'Base',
				explorerUrl: 'https://basescan.org',
				address: '0x000000000000000000000000000000000000dead',
				blockNumber: 75_717_205,
				verifiedAtUnix: NOW_SEC,
				siblings: [],
				message:
					'Address is NOT registered in the canonical append-only SiblingRegistry on this chain.',
				compliance: verifiedChainPayload.compliance
			})
		})
	);

	await page.route(`**/api/v1/verify/${GRAD_TOKEN}`, (route) =>
		route.fulfill({
			status: 200,
			contentType: 'application/json',
			headers: {
				'access-control-allow-origin': '*',
				'cache-control': 'public, max-age=15'
			},
			body: JSON.stringify({
				address: GRAD_TOKEN,
				verifiedOnAnyChain: true,
				verifiedChains: [8453, 4663],
				source: 'on_chain_rpc_only',
				verifiedAtUnix: NOW_SEC,
				compliance: verifiedChainPayload.compliance,
				results: [
					verifiedChainPayload,
					{
						...verifiedChainPayload,
						chainId: 4663,
						chainName: 'Robinhood Chain',
						explorerUrl: 'https://robinhoodchain.blockscout.com'
					}
				]
			})
		})
	);
}

test('explorer renders launches, dynamic chain footer, verifier validation, and OG metadata', async ({
	page
}) => {
	const pageErrors: Error[] = [];
	page.on('pageerror', (err) => pageErrors.push(err));
	await installMockApiAndWallet(page);

	await page.goto('/');
	await expect(page.getByRole('heading', { name: /Rug-Resistant/i })).toBeVisible();
	await expect(page.getByText('Vault Guardian')).toBeVisible();
	await expect(page.getByText('Sealed Aegis')).toBeVisible();

	// OpenGraph + Twitter card tags
	await expect(page.locator('meta[property="og:image"]')).toHaveAttribute(
		'content',
		'https://thesafe.st/og-image.png'
	);
	await expect(page.locator('meta[name="twitter:card"]')).toHaveAttribute(
		'content',
		'summary_large_image'
	);

	// Dynamic chain footer reacts to mainnet-only chain selector (zero testnets in dropdown)
	const footer = page.getByTestId('protocol-footer');
	await expect(footer).toContainText('Base');
	await expect(footer).toContainText('Factory 0x26bc');

	const chainSelect = page.getByLabel('Select EVM network');
	const navOptionValues = await chainSelect.locator('option').evaluateAll((els) =>
		els.map((el) => (el as HTMLOptionElement).value)
	);
	expect(navOptionValues).toEqual(['8453', '4663']);

	const filterSelect = page.getByLabel('Filter by chain');
	const filterOptionValues = await filterSelect.locator('option').evaluateAll((els) =>
		els.map((el) => (el as HTMLOptionElement).value)
	);
	expect(filterOptionValues).toEqual(['all', '8453', '4663']);

	await chainSelect.selectOption('4663');
	await expect(footer).toContainText('Robinhood Chain');
	await expect(footer).toContainText('Factory 0x26bc');

	await chainSelect.selectOption('8453');
	await expect(footer).toContainText('Factory 0x26bc');

	// Direct on-chain verifier validation
	await page.locator('#token-verify-input').fill('not-an-address');
	await page.getByRole('button', { name: 'Verify' }).click();
	await expect(page.getByText(/valid 0x token address/i)).toBeVisible();

	expect(pageErrors).toEqual([]);
});

test('launch wizard validates inputs, switches presets, enables V2 on Base, and disables V2 on Robinhood', async ({
	page
}) => {
	await installMockApiAndWallet(page);
	await page.goto('/launch');

	await expect(page.getByRole('heading', { name: /Launch a token in one screen/i })).toBeVisible();
	await page.getByRole('button', { name: /Customize settings \(optional\)/i }).click();
	await page.getByRole('button', { name: /Micro/i }).click();
	await page.getByRole('button', { name: /Deep/i }).click();

	const v2Button = page.getByRole('button', { name: /Uniswap V2/i });
	await expect(v2Button).toBeEnabled();

	const chainSelect = page.getByLabel('Select EVM network');
	await chainSelect.selectOption('4663');
	await expect(v2Button).toBeDisabled();
	await expect(v2Button).toContainText('NOT ON THIS CHAIN');

	// Lockup slider updates displayed days
	const lockupSlider = page.locator('input[type="range"]').first();
	await lockupSlider.fill('14');
	await expect(page.getByText('14 days', { exact: true })).toBeVisible();
});

test('pre-grad token dashboard renders SVG chart, impact cap, decoded revert error, and boost commit', async ({
	page
}) => {
	const revertHex = encodeErrorResult({
		abi: ABIS.safeSuperToken,
		errorName: 'OpeningTxCapExceeded'
	});
	await installMockApiAndWallet(page, { simulateRevertHex: revertHex });
	await page.goto(`/token/84532/${PREGRAD_TOKEN}`);

	await expect(page.getByText('RUG-RESISTANT VERIFIED')).toBeVisible();
	const chart = page.getByTestId('curve-price-chart');
	await expect(chart.locator('svg[role="img"]')).toBeVisible();
	await chart.getByRole('button', { name: /Trade Prices/i }).click();
	await expect(chart.locator('svg[role="img"] circle')).toHaveCount(2);

	// Connect mock wallet
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
	await expect(page.getByText('0x1111...1111').first()).toBeVisible();
	await expect(page.getByText('Commit Open (0-42h)')).toBeVisible();

	// Oversized buy trips 3.00% impact cap guard
	const spendInput = page.locator('input[inputmode="decimal"]').first();
	await spendInput.fill('2');
	await expect(page.getByText(/\/ 3\.00% max/i)).toHaveClass(/text-error/);
	await expect(page.getByRole('button', { name: /Buy VGRD Now/i })).toBeDisabled();

	// First buy of a token requires the one-time lockup acknowledgment.
	await page.getByTestId('first-buy-ack').locator('input[type=checkbox]').check({ force: true });
	// Normal buy simulates an OpeningTxCapExceeded revert -> decoded into human-readable message
	await spendInput.fill('0.002');
	await expect(page.getByRole('button', { name: /Buy VGRD Now/i })).toBeEnabled();
	await page.getByRole('button', { name: /Buy VGRD Now/i }).click();
	await expect(page.getByText(/Opening phase tx cap: single buys are limited to 0\.25%/i)).toBeVisible();
});

test('graduated token dashboard renders Uniswap deep-link, FDC queue, pull-payout CTA, and CTO proposals', async ({
	page
}) => {
	await installMockApiAndWallet(page);
	await page.goto(`/token/84532/${GRAD_TOKEN}`);

	await expect(page.getByTestId('graduated-dex-panel')).toBeVisible();
	await expect(page.getByTestId('uniswap-swap-cta')).toHaveAttribute(
		'href',
		`https://app.uniswap.org/swap?chain=base_sepolia&inputCurrency=NATIVE&outputCurrency=${GRAD_TOKEN}`
	);
	await expect(page.getByTestId('sealed-pool-link')).toHaveAttribute(
		'href',
		/sepolia\.basescan\.org\/nft\/.*\/98765/
	);
	await expect(page.getByTestId('fdc-queued-tokens')).toContainText('125.00K AEGS');

	// Connect wallet to expose pull-fallback pending payout claims
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
	const pullBanner = page.getByTestId('pending-pull-payout-banner');
	await expect(pullBanner).toBeVisible();
	await expect(pullBanner).toContainText('Claim Curve ETH (0.0125 ETH)');
	await expect(pullBanner).toContainText('Claim DEX ETH (0.025 ETH)');

	// Live CTO proposal cards with status badges and contextual actions
	const cards = page.getByTestId('cto-proposal-cards');
	await expect(cards).toContainText('Proposal #3');
	await expect(cards).toContainText('ACTIVE');
	await expect(cards).toContainText('Proposal #2');
	await expect(cards).toContainText('EXECUTABLE');
	await expect(cards).toContainText('Proposal #1');
	await expect(cards).toContainText('EXPIRED > 7d');
	await expect(cards.getByRole('button', { name: 'Execute Proposal #2' })).toBeVisible();

	// Verified Creator Updates (§7.5) timeline & structured composer
	const timeline = page.getByTestId('creator-updates-timeline');
	await expect(timeline).toBeVisible();
	await expect(timeline).toContainText('Q0 Sealed Liquidity & Verifier Launch');
	await expect(timeline).toContainText('ON-CHAIN ANCHORED');
	await expect(timeline.getByRole('link', { name: /Proof Link/i })).toHaveAttribute(
		'href',
		'https://x.com/thesafest/status/1234567890'
	);
	await expect(page.getByTestId('creator-update-composer')).toBeVisible();
});

test('standalone /whitepaper renders themed markdown spec, TOC navigation, tables, and code without Google Docs links', async ({
	page
}) => {
	const pageErrors: Error[] = [];
	page.on('pageerror', (err) => pageErrors.push(err));
	await installMockApiAndWallet(page);

	await page.goto('/');
	await page.getByRole('navigation').getByRole('link', { name: 'Whitepaper' }).click();
	await expect(page).toHaveURL(/\/whitepaper$/);

	await expect(
		page.getByRole('heading', { name: 'TheSafe.st: SafeSuperToken Whitepaper', level: 1 })
	).toBeVisible();
	await expect(page.getByTestId('whitepaper-hero')).toContainText('REVISED 2026-12-28 (V1.1)');
	await expect(page.getByTestId('whitepaper-article')).toContainText('function addLiquidity');
	await expect(page.getByTestId('whitepaper-article')).toContainText('Document Control');

	// Verify interactive § cross-reference links resolve to in-page anchors
	const sec11Link = page
		.getByTestId('whitepaper-hero')
		.getByRole('link', { name: '§11' })
		.first();
	await expect(sec11Link).toHaveAttribute('href', /^#11-document-control/);

	// Verify sticky TOC filters cleanly
	const toc = page.getByTestId('whitepaper-toc');
	await expect(toc).toBeVisible();
	await toc.getByLabel('Filter whitepaper sections').fill('Solana');
	await expect(toc).toContainText('4.9 Solana LP adapter');

	// Zero external Google Docs links anywhere on the page
	const googleDocLinks = await page.locator('a[href*="docs.google.com"]').count();
	expect(googleDocLinks).toBe(0);
	expect(pageErrors).toEqual([]);
});

test('public /verify portal displays verified sibling proofs, unofficial warnings, and scanner API snippet', async ({
	page
}) => {
	const pageErrors: Error[] = [];
	page.on('pageerror', (err) => pageErrors.push(err));
	await installMockApiAndWallet(page);

	await page.goto(`/verify?address=${GRAD_TOKEN}&chain=8453`);
	const verifyChainOptions = await page
		.locator('#verifier-chain-select option')
		.evaluateAll((els) => els.map((el) => (el as HTMLOptionElement).value));
	expect(verifyChainOptions).toEqual(['all', '8453', '4663']);

	const verdict = page.getByTestId('verify-verdict-card');
	await expect(verdict).toContainText('VERIFIED OFFICIAL SIBLING');
	await expect(verdict).toContainText('Sealed Aegis / $AEGS');
	await expect(verdict).toContainText('on_chain_rpc_only');
	await expect(page.getByText('Sealed NFT Position #98765')).toBeVisible();
	await expect(page.getByTestId('scanner-integration-card')).toContainText(
		`/api/v1/verify/8453/${GRAD_TOKEN}`
	);

	// Test unofficial address check
	await page.getByRole('button', { name: /Unofficial Address/i }).click();
	await expect(verdict).toContainText('UNOFFICIAL / NOT REGISTERED');
	await expect(verdict).toContainText('NOT in SiblingRegistry'.toUpperCase());

	// Test cross-chain scan across both Base (8453) and Robinhood Chain (4663)
	await page.locator('#verifier-address-input').fill(GRAD_TOKEN);
	await page.locator('#verifier-chain-select').selectOption('all');
	await page.getByRole('button', { name: 'Verify On-Chain' }).click();
	await expect(page.getByTestId('cross-chain-summary')).toContainText('VERIFIED ON 2 CHAIN(S)');
	expect(pageErrors).toEqual([]);
});

test('standalone /genesis charter page renders all 7 articles and tables cleanly', async ({
	page
}) => {
	const pageErrors: Error[] = [];
	page.on('pageerror', (err) => pageErrors.push(err));
	await installMockApiAndWallet(page);

	await page.goto('/genesis');
	await expect(page.getByTestId('genesis-hero')).toContainText(
		'Genesis Platform Community Token Charter'
	);
	await expect(page.getByTestId('genesis-hero')).toContainText('WHITEPAPER §7.6');
	await expect(page.getByTestId('genesis-toc')).toContainText('Article I');
	await expect(page.getByTestId('genesis-toc')).toContainText('Article VII');
	await expect(page.getByTestId('genesis-article')).toContainText('Eat Your Own Cooking');
	await expect(page.getByTestId('genesis-article')).toContainText('Permanently Non-Governable');
	expect(await page.locator('a[href*="docs.google.com"]').count()).toBe(0);
	expect(pageErrors).toEqual([]);
});

test('standalone /audit security review portal renders scope, honest status, download link, and SHA-256', async ({
	page
}) => {
	const pageErrors: Error[] = [];
	page.on('pageerror', (err) => pageErrors.push(err));
	await installMockApiAndWallet(page);

	await page.goto('/audit');
	await expect(page.getByTestId('audit-hero')).toContainText('OPEN SECURITY REVIEW');
	await expect(page.getByTestId('audit-hero')).toContainText(
		'V1 OPEN BETA · SELF-AUDITED · EXTERNAL AUDIT PENDING'
	);
	await expect(page.getByTestId('audit-download-cta')).toHaveAttribute(
		'href',
		AUDIT_BUNDLE_META.downloadPath
	);
	await expect(page.getByTestId('audit-sha256')).toHaveText(AUDIT_BUNDLE_META.sha256);
	await expect(page.getByTestId('audit-toc')).toContainText('Pre-Audit Security Findings');
	await expect(page.getByTestId('audit-article')).toContainText('F-01');
	await expect(page.getByTestId('audit-article')).toContainText('forge test --no-match-path');
	await expect(page.getByRole('link', { name: 'GitHub Repo' })).toHaveAttribute(
		'href',
		'https://github.com/Degen-Studios/thesafe.st'
	);
	await expect(
		page.getByTestId('audit-hero').getByRole('link', { name: 'GitHub Private Vulnerability Reporting' })
	).toHaveAttribute('href', 'https://github.com/Degen-Studios/thesafe.st/security/advisories/new');
	expect(await page.locator('a[href*="docs.google.com"]').count()).toBe(0);
	expect(pageErrors).toEqual([]);
});

test('mobile viewport has zero horizontal overflow, keyboard focus works, and 404 renders branded page', async ({
	page
}) => {
	await installMockApiAndWallet(page);
	await page.setViewportSize({ width: 390, height: 844 });

	for (const route of [
		'/',
		'/launch',
		'/verify',
		`/verify?address=${GRAD_TOKEN}&chain=8453`,
		'/audit',
		'/whitepaper',
		'/genesis',
		`/token/84532/${GRAD_TOKEN}`
	]) {
		await page.goto(route);
		await page.waitForLoadState('networkidle');
		const overflow = await page.evaluate(
			() => document.documentElement.scrollWidth - window.innerWidth
		);
		expect(overflow, `horizontal overflow on ${route}`).toBeLessThanOrEqual(1);
	}

	// Keyboard tab reaches interactive navigation
	await page.goto('/');
	await page.keyboard.press('Tab');
	const activeTag = await page.evaluate(() => document.activeElement?.tagName ?? '');
	expect(['A', 'BUTTON', 'INPUT', 'SELECT']).toContain(activeTag);

	// Branded custom 404 boundary
	const resp = await page.goto('/nonexistent-route-phase4');
	expect(resp?.status()).toBe(404);
	await expect(page.getByRole('heading', { name: 'Page Not Found' })).toBeVisible();
	await expect(page.getByRole('link', { name: 'Return to Explorer' })).toBeVisible();
});

test('token page chain badge shows the chain name, not the numeric id, on Base and Robinhood Chain', async ({
	page
}) => {
	await installMockApiAndWallet(page);
	for (const [chainId, label] of [
		[8453, 'Chain: Base'],
		[4663, 'Chain: Robinhood Chain']
	] as const) {
		await page.route(`**/api/v1/launches/${chainId}/${PREGRAD_TOKEN}`, (route) =>
			route.fulfill({
				status: 200,
				contentType: 'application/json',
				body: JSON.stringify({
					launch: { ...PREGRAD_LAUNCH, chain_id: chainId },
					externalSiblings: [],
					safety: {
						classification: 'rug_resistant_verified',
						registeredInSiblingRegistry: true,
						fixedSupplyVerified: true,
						totalSupply: '1000000000000000000000000000',
						lpSealed: false,
						sealedPositionId: null,
						zeroAdminFactory: true,
						whaleWallBps: 100,
						maxPriceImpactBps: 300,
						t2CircuitBreakerActive: false,
						t2PausedUntil: '0',
						tradingNeverPaused: true
					},
					live: null
				})
			})
		);
		await page.route(`**/api/v1/launches/${chainId}/${PREGRAD_TOKEN}/**`, (route) =>
			route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ trades: [], events: [], updates: [] }) })
		);
		await page.goto(`/token/${chainId}/${PREGRAD_TOKEN}`);
		const badge = page.getByTitle(`Chain ID ${chainId}`).first();
		await expect(badge).toContainText(label);
		await expect(page.getByText(`Chain ${chainId}`, { exact: true })).toHaveCount(0);
	}
});

test('navbar chain dropdown swaps only the chain in the token URL and keeps the view', async ({ page }) => {
	await installMockApiAndWallet(page);
	await page.goto(`/token/8453/${PREGRAD_TOKEN}`);
	const chainSelect = page.getByLabel('Select EVM network');
	await chainSelect.selectOption('4663');
	await expect(page).toHaveURL(new RegExp(`/token/4663/${PREGRAD_TOKEN}$`));
	await chainSelect.selectOption('8453');
	await expect(page).toHaveURL(new RegExp(`/token/8453/${PREGRAD_TOKEN}$`));
});

test('navbar wallet switch shows only when the wallet chain differs from the viewed chain', async ({ page }) => {
	await installMockApiAndWallet(page, { walletChainHex: '0x2105' });
	await page.goto('/?chain=8453');
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
	await expect(page.getByRole('button', { name: 'Disconnect' })).toBeVisible();
	await expect(page.getByTestId('wallet-switch')).toHaveCount(0);
});

test('navbar wallet switch names the wallet chain and hides after chainChanged to Base', async ({ page }) => {
	await installMockApiAndWallet(page, { walletChainHex: '0x14a34' });
	await page.goto('/?chain=8453');
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
	const switchButton = page.getByTestId('wallet-switch');
	await expect(switchButton).toBeVisible();
	await expect(switchButton).toHaveAccessibleName(/^Switch wallet to Base\./);
	await expect(switchButton).toHaveAttribute('title', 'Your wallet is on Base Sepolia. Switch it to Base to trade here.');
	await expect(page.getByTestId('wallet-chain-hint')).toHaveText('Wallet: Base Sepolia');
	await page.evaluate(() => {
		(window as unknown as { __mockEmitChainChanged: (hex: string) => void }).__mockEmitChainChanged('0x2105');
	});
	await expect(switchButton).toHaveCount(0);
});

test('buy panel explains unlock timing, buy input modes, and token price impact', async ({ page }) => {
	await installMockApiAndWallet(page);
	await page.goto(`/token/84532/${PREGRAD_TOKEN}`);
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();

	const hint = page.getByTestId('buy-mode-hint');
	await expect(hint).toHaveText("Type how much ETH to spend; we estimate the tokens you'll get. Same buy either way.");
	await page.getByRole('button', { name: 'Receive tokens' }).click();
	await expect(hint).toHaveText('Type how many tokens you want; we estimate the ETH cost. Same buy either way.');
	await page.getByRole('button', { name: 'Spend ETH' }).click();

	await page.locator('input[inputmode="decimal"]').first().fill('0.002');
	await expect(page.getByText('Token price impact', { exact: true })).toBeVisible();
	await expect(page.getByText('Price Impact', { exact: true })).toHaveCount(0);
	await expect(page.getByTestId('price-impact-note')).toHaveText("How much this trade moves the token's price, not a fee. Trades that would move it 3% or more are rejected.");

	const unlock = page.getByText(/^Locked for 7 days\./);
	await expect(unlock).toContainText("After that, your tokens unlock steadily until they are fully unlocked, 3.5 to 7 days later (faster the longer you have held).");
	await expect(unlock).toContainText('A buy now starts unlocking');
	await expect(unlock).toContainText('at the latest. Nothing unlocks all at once.');

	const ack = page.getByTestId('first-buy-ack');
	if (await ack.count()) {
		await expect(ack).toContainText('I understand tokens I buy are locked for 7 days, then unlock steadily over 3.5 to 7 days.');
	}
});

const SAFEST_TOKEN = '0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D';

function safestLaunch(chainId: number, extra: Record<string, unknown> = {}) {
	return {
		...PREGRAD_LAUNCH,
		chain_id: chainId,
		token: SAFEST_TOKEN.toLowerCase(),
		name: 'TheSafest',
		symbol: 'SAFEST',
		volume_eth: '0',
		...extra
	};
}

test('explorer pins $SAFEST first under every sort and chain filter without duplicates', async ({
	page
}) => {
	await installMockApiAndWallet(page);
	const base = { ...PREGRAD_LAUNCH, chain_id: 8453 };
	const robinhood = { ...GRAD_LAUNCH, chain_id: 4663 };
	await page.route(/\/api\/v1\/launches(\?.*)?$/, (route) => {
		const url = new URL(route.request().url());
		const chain = url.searchParams.get('chain_id');
		const venue = url.searchParams.get('venue');
		let launches: Record<string, unknown>[] =
			chain === '8453'
				? [base, safestLaunch(8453)]
				: chain === '4663'
					? [robinhood, safestLaunch(4663)]
					: [base, robinhood];
		if (venue === '1') launches = launches.filter((l) => l.venue === 1);
		return route.fulfill({
			status: 200,
			contentType: 'application/json',
			body: JSON.stringify({ launches, count: launches.length })
		});
	});
	// Detail lookups fill in $SAFEST when the list response leaves it out.
	for (const chainId of [8453, 4663]) {
		await page.route(new RegExp('/api/v1/launches/' + chainId + '/' + SAFEST_TOKEN + '$', 'i'), (route) =>
			route.fulfill({
				status: 200,
				contentType: 'application/json',
				body: JSON.stringify({ launch: safestLaunch(chainId), externalSiblings: [], safety: null, live: null })
			})
		);
	}

	await page.goto('/');
	const cards = page.locator('[data-testid="pinned-platform-token"], [data-testid="launch-card"]');
	const chainFilter = page.getByLabel('Filter by chain');
	const sort = page.getByLabel('Sort launches');

	// Default chain filter is Base: one pinned card, first, labeled neutrally, with the brand logo.
	await expect(cards.first()).toHaveAttribute('data-testid', 'pinned-platform-token');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(1);
	await expect(page.getByTestId('platform-token-label')).toHaveText('Launchpad token');
	await expect(cards.first().locator('img[src="/logo.svg"]')).toHaveCount(1);

	await sort.selectOption('volume');
	await expect(cards.first()).toHaveAttribute('data-testid', 'pinned-platform-token');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(1);

	await chainFilter.selectOption('4663');
	await expect(cards.first()).toHaveAttribute('href', '/token/4663/' + SAFEST_TOKEN.toLowerCase());
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(1);

	// All Chains with $SAFEST missing from the list: both are fetched and pinned first.
	await chainFilter.selectOption('all');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(2);
	await expect(cards.nth(0)).toHaveAttribute('href', '/token/8453/' + SAFEST_TOKEN.toLowerCase());
	await expect(cards.nth(1)).toHaveAttribute('href', '/token/4663/' + SAFEST_TOKEN.toLowerCase());
	await expect(cards).toHaveCount(4);

	// $SAFEST stays pinned under every venue and stage filter, even when it does
	// not match them (it is Uniswap V4 and still on the curve).
	await page.getByLabel('Filter by DEX venue').selectOption('1');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(2);
	await expect(cards.nth(0)).toHaveAttribute('href', '/token/8453/' + SAFEST_TOKEN.toLowerCase());
	await expect(cards.nth(1)).toHaveAttribute('href', '/token/4663/' + SAFEST_TOKEN.toLowerCase());

	await page.getByLabel('Filter by DEX venue').selectOption('all');
	const stageFilter = page.getByLabel('Filter by graduation state');
	await stageFilter.selectOption('graduated');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(2);
	await expect(cards.first()).toHaveAttribute('data-testid', 'pinned-platform-token');

	await chainFilter.selectOption('8453');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(1);
	await expect(cards.first()).toHaveAttribute('href', '/token/8453/' + SAFEST_TOKEN.toLowerCase());
});
