// apps/web/tests/e2e/v1-1-phase1.spec.ts
import { expect, test, type Page } from '@playwright/test';

const MOCK_WALLET = '0x1111111111111111111111111111111111111111';
const PHASE_TOKEN = '0x4444444444444444444444444444444444444444';
const NOW_SEC = Math.floor(Date.now() / 1000);

// Exact site-wide banner copy while new launches are paused.
const PAUSE_BANNER_TEXT =
	'New launches paused while v1.1 curve upgrades are finalized. Existing tokens trade normally.';

// 1B tokens in wei. The token page falls back to this total supply when the
// API safety payload omits totalSupply, so trade sizes are computed against it.
const TOTAL_SUPPLY_WEI = 1_000_000_000n * 10n ** 18n;

const PHASE_LAUNCH = {
	chain_id: 84532,
	launch_id: '0x' + 'aa'.repeat(32),
	token: PHASE_TOKEN,
	name: 'Phase One Probe',
	symbol: 'PHSE',
	curve: '0x4444444444444444444444444444444444444401',
	lp_adapter: '0x4444444444444444444444444444444444444402',
	fdc: '0x4444444444444444444444444444444444444403',
	treasury: '0x4444444444444444444444444444444444444404',
	boost_vault: '0x4444444444444444444444444444444444444405',
	governor: '0x4444444444444444444444444444444444444406',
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
	volume_eth: '0',
	trade_count: 0,
	deployed_block: 76_495_100,
	deployed_timestamp: NOW_SEC - 3 * 86_400
};

const json = (body: unknown) => ({
	status: 200,
	contentType: 'application/json',
	body: JSON.stringify(body)
});

/** Trade size as basis points of the fallback total supply. */
function bpsWei(bps: number): string {
	return ((TOTAL_SUPPLY_WEI * BigInt(bps)) / 10_000n).toString();
}

function buyRow(opts: {
	id: number;
	trader: string;
	bps: number;
	timestamp: number;
}): Record<string, unknown> {
	return {
		id: opts.id,
		chain_id: 84532,
		token: PHASE_TOKEN,
		side: 'buy',
		trader: opts.trader,
		eth_amount: '50000000000000000',
		token_amount: bpsWei(opts.bps),
		impact_bps: 12,
		tx_hash: '0x' + opts.id.toString(16).padStart(64, '0'),
		log_index: opts.id,
		block_number: 76_495_200 + opts.id,
		block_timestamp: opts.timestamp
	};
}

/** Minimal EIP-6963 mock wallet that starts on Base Sepolia (0x14a34). */
async function installMockWallet(page: Page) {
	await page.addInitScript((account) => {
		let connected = false;
		const provider = {
			isMetaMask: true,
			async request({ method }: { method: string }) {
				if (method === 'eth_requestAccounts') {
					connected = true;
					return [account];
				}
				if (method === 'eth_accounts') return connected ? [account] : [];
				// Match the mocked token page chain (84532, Base Sepolia).
				if (method === 'eth_chainId') return '0x14a34';
				if (method === 'eth_getBalance') return '0x0de0b6b3a7640000';
				return '0x0';
			},
			on() {},
			removeListener() {}
		};
		(window as unknown as { ethereum?: unknown }).ethereum = provider;
		window.addEventListener('eip6963:requestProvider', () => {
			window.dispatchEvent(
				new CustomEvent('eip6963:announceProvider', {
					detail: Object.freeze({
						info: {
							uuid: '00000000-0000-4000-8000-000000000004',
							name: 'Mock MetaMask',
							icon: 'data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg"/>',
							rdns: 'io.metamask.mock'
						},
						provider
					})
				})
			);
		});
	}, MOCK_WALLET);
}

async function installMocks(page: Page) {
	await installMockWallet(page);

	await page.route('**/health', (route) => route.fulfill(json({ status: 'ok', database: 'connected' })));
	await page.route('**/api/v1/chains', (route) =>
		route.fulfill(
			json({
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
		)
	);
	await page.route('**/api/v1/events/stream', (route) =>
		route.fulfill({ status: 200, contentType: 'text/event-stream', body: '' })
	);
	await page.route(/\/api\/v1\/launches(\?.*)?$/, (route) =>
		route.fulfill(json({ launches: [PHASE_LAUNCH], count: 1 }))
	);
	// Default to no trades; tests re-register this route to drive bundling cases.
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/trades$/i, (route) =>
		route.fulfill(json({ trades: [] }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/wallet\//i, (route) =>
		route.fulfill(
			json({
				chainId: 84532,
				token: PHASE_TOKEN,
				address: MOCK_WALLET,
				totalBalance: '0',
				freeBalance: '0',
				sellableBalance: '0',
				lockedBalance: '0',
				unlockedPercentBps: 0,
				activeBucketCount: '0',
				lockupPeriodSeconds: String(7 * 86_400),
				tenureSeconds: '0',
				rampDiscountBps: 0,
				ctoMinAgeMet: false,
				twab14d: '0',
				chainTimestamp: String(NOW_SEC),
				pendingCurvePayout: '0',
				pendingDexPayout: '0',
				cohorts: []
			})
		)
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/(liquidity|boost|governance)$/i, (route) =>
		route.fulfill(json({ events: [] }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/updates$/i, (route) =>
		route.fulfill(json({ updates: [] }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+$/i, (route) =>
		route.fulfill(
			json({
				launch: PHASE_LAUNCH,
				externalSiblings: [],
				safety: { registeredInSiblingRegistry: true, lpSealed: false, sealedPositionId: null },
				live: {
					ethRaised: '4200000000000000000',
					graduationTarget: '12000000000000000000',
					virtualEthReserve: '7200000000000000000',
					virtualTokenReserve: '416666666000000000000000000',
					graduated: false,
					ctoProposals: []
				}
			})
		)
	);
}

async function connectWallet(page: Page) {
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
}

/** Fill a normal buy size and tick the one-time first-buy lockup ack. */
async function prepareBuy(page: Page) {
	await page.locator('input[inputmode="decimal"]').first().fill('0.002');
	const ack = page.getByTestId('first-buy-ack');
	if (await ack.count()) {
		await ack.locator('input[type=checkbox]').check({ force: true });
	}
}

test('launch pause banner and disabled launch controls show site-wide while trading stays open', async ({
	page
}) => {
	await installMocks(page);

	await page.goto('/');
	const banner = page.getByTestId('launch-pause-banner');
	await expect(banner).toBeVisible();
	await expect(banner).toHaveText(PAUSE_BANNER_TEXT);
	await expect(page.getByTestId('nav-launch-btn')).toBeDisabled();
	await expect(page.getByTestId('home-launch-btn')).toBeDisabled();

	await page.goto('/launch');
	await expect(page.getByTestId('launch-pause-banner')).toHaveText(PAUSE_BANNER_TEXT);
	await expect(page.getByTestId('launch-page-pause-notice')).toContainText('Browse existing tokens');
	const submit = page.getByTestId('launch-submit-btn');
	await expect(submit).toBeDisabled();
	await expect(submit).toContainText('New Launches Paused for v1.1');
	await expect(submit).toHaveAttribute(
		'title',
		'New launches are paused while v1.1 curve upgrades are finalized.'
	);

	await page.goto('/whitepaper');
	await expect(page.getByTestId('launch-pause-banner')).toHaveText(PAUSE_BANNER_TEXT);
	await expect(page.getByTestId('whitepaper-launch-btn')).toBeDisabled();

	// The pause never touches trading: the token Buy flow stays fully open.
	await page.goto(`/token/84532/${PHASE_TOKEN}`);
	await expect(page.getByTestId('launch-pause-banner')).toHaveText(PAUSE_BANNER_TEXT);
	await connectWallet(page);
	await prepareBuy(page);
	await expect(page.getByRole('button', { name: /Buy PHSE on Curve/i })).toBeEnabled();
});

test('TLDR fixed-supply wording appears on home, launch, and token pages', async ({ page }) => {
	await installMocks(page);
	const phrase = '1B per chain, separate markets, no bridge in v1.';

	await page.goto('/');
	await expect(page.getByTestId('tldr-panel')).toContainText(phrase);

	await page.goto('/launch');
	await expect(page.getByTestId('tldr-panel')).toContainText(phrase);

	await page.goto(`/token/84532/${PHASE_TOKEN}`);
	await expect(page.getByTestId('tldr-panel')).toContainText(phrase);

	// The Safety Checklist repeats the same fact next to the fixed-supply proof.
	const fixedSupplyItem = page
		.locator('li')
		.filter({ hasText: '1B Fixed Supply Per Chain & Zero Mint Path' });
	await expect(fixedSupplyItem).toContainText(phrase);
});

test('bundling warning flags three near-cap wallets but never blocks trading', async ({ page }) => {
	await installMocks(page);
	await page.goto(`/token/84532/${PHASE_TOKEN}`);

	// Small, ordinary buys never trigger the informational banner.
	await expect(page.getByTestId('bundling-warning-banner')).toHaveCount(0);

	// Three distinct wallets each buy 0.25% of supply within two minutes.
	const bundledWallets = [
		'0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
		'0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
		'0xcccccccccccccccccccccccccccccccccccccccc'
	];
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/trades$/i, (route) =>
		route.fulfill(
			json({
				trades: bundledWallets.map((trader, i) =>
					buyRow({ id: i + 1, trader, bps: 25, timestamp: NOW_SEC - 100 + i * 40 })
				)
			})
		)
	);
	await page.reload();

	const banner = page.getByTestId('bundling-warning-banner');
	await expect(banner).toBeVisible();
	await expect(banner).toContainText('3 separate wallets');
	await expect(banner).toContainText('0.75%');
	await banner.locator('summary').click();
	await expect(banner.locator('ul li')).toHaveCount(3);

	// The warning is informational only: buying stays open.
	await connectWallet(page);
	await prepareBuy(page);
	await expect(page.getByRole('button', { name: /Buy PHSE on Curve/i })).toBeEnabled();
});