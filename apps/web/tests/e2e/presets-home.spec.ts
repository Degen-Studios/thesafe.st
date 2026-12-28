// apps/web/tests/e2e/presets-home.spec.ts
import { expect, test, type Page } from '@playwright/test';

const MOCK_WALLET = '0x1111111111111111111111111111111111111111';
const PREGRAD_TOKEN = '0x2222222222222222222222222222222222222222';
const SAFEST_TOKEN = '0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D';
const NOW_SEC = Math.floor(Date.now() / 1000);

const PREGRAD_LAUNCH = {
	chain_id: 8453,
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
	deployed_block: 100,
	deployed_timestamp: NOW_SEC - 3 * 86_400
};

const SAFEST_LAUNCH = {
	...PREGRAD_LAUNCH,
	token: SAFEST_TOKEN.toLowerCase(),
	name: 'TheSafest',
	symbol: 'SAFEST',
	eth_raised: '100000000000000000',
	volume_eth: '0',
	deployed_block: 50,
	deployed_timestamp: NOW_SEC - 10 * 86_400
};

const OTHER_LAUNCH = {
	...PREGRAD_LAUNCH,
	token: '0x4444444444444444444444444444444444444444',
	name: 'Deep Riser',
	symbol: 'DEEP',
	eth_raised: '9000000000000000000',
	volume_eth: '1000000000000000000',
	deployed_block: 120,
	deployed_timestamp: NOW_SEC - 86_400
};

const json = (body: unknown) => ({
	status: 200,
	contentType: 'application/json',
	body: JSON.stringify(body)
});

async function installMocks(page: Page) {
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
				// Match the mocked launch chain (8453) so the trade panel shows submit.
				if (method === 'eth_chainId') return '0x2105';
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
							uuid: '00000000-0000-4000-8000-000000000002',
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

	await page.route('**/health', (route) => route.fulfill(json({ status: 'ok', database: 'connected' })));
	await page.route('**/api/v1/chains', (route) => route.fulfill(json({ chains: [] })));
	await page.route('**/api/v1/events/stream', (route) =>
		route.fulfill({ status: 200, contentType: 'text/event-stream', body: '' })
	);
	await page.route(/\/api\/v1\/launches(\?.*)?$/, (route) =>
		route.fulfill(json({ launches: [PREGRAD_LAUNCH, OTHER_LAUNCH, SAFEST_LAUNCH], count: 3 }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/trades$/i, (route) =>
		route.fulfill(
			json({
				trades: [
					{
						id: 1,
						chain_id: 8453,
						token: PREGRAD_TOKEN,
						side: 'buy',
						trader: MOCK_WALLET,
						eth_amount: '50000000000000000',
						token_amount: '1000000000000000000000',
						impact_bps: 10,
						tx_hash: '0x' + 'ab'.repeat(32),
						log_index: 0,
						block_number: 110,
						block_timestamp: NOW_SEC - 600
					}
				]
			})
		)
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/wallet\//i, (route) =>
		route.fulfill(
			json({
				chainId: 8453,
				token: PREGRAD_TOKEN,
				address: MOCK_WALLET,
				totalBalance: '5000000000000000000000000',
				freeBalance: '2000000000000000000000000',
				sellableBalance: '2000000000000000000000000',
				lockedBalance: '3000000000000000000000000',
				unlockedPercentBps: 4000,
				activeBucketCount: '2',
				lockupPeriodSeconds: String(7 * 86_400),
				tenureSeconds: String(15 * 86_400),
				rampDiscountBps: 5000,
				ctoMinAgeMet: true,
				twab14d: '0',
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
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+$/i, (route) => {
		const isSafest = route.request().url().toLowerCase().includes(SAFEST_TOKEN.toLowerCase());
		const launch = isSafest ? SAFEST_LAUNCH : PREGRAD_LAUNCH;
		return route.fulfill(
			json({
				launch,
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
		);
	});
}

test('home hides delisted $SAFEST hero and ticker entries while showing ticker above verifier and suites above status cards', async ({
	page
}) => {
	await installMocks(page);
	await page.goto('/');
	await expect(page.getByTestId('platform-hero')).toHaveCount(0);

	const ticker = page.getByTestId('live-ticker');
	await expect(ticker).toBeVisible();
	// Idle fallback: no live SSE events, so non-delisted history fills the ticker.
	await expect(ticker).toContainText('New launch');
	await expect(ticker).toContainText('Buy');
	await expect(ticker).not.toContainText('$SAFEST');

	const tickerBox = await ticker.boundingBox();
	const verifierBox = await page.getByText('Check a Token Address').boundingBox();
	expect(tickerBox && verifierBox && tickerBox.y < verifierBox.y).toBeTruthy();

	const suites = await page.getByRole('heading', { name: 'Launched Tokens' }).boundingBox();
	const status = await page.getByText('Live Sync Status').boundingBox();
	expect(suites && status && suites.y < status.y).toBeTruthy();
});

test('Explore sorts by market cap and omits delisted $SAFEST', async ({ page }) => {
	await installMocks(page);
	await page.goto('/');
	const cards = page.locator('[data-testid="pinned-platform-token"], [data-testid="launch-card"]');
	await page.getByLabel('Sort launches').selectOption('marketcap');
	await expect(page.getByTestId('pinned-platform-token')).toHaveCount(0);
	await expect(cards).toHaveCount(2);
	await expect(cards.nth(0)).toContainText('Deep Riser');
	await expect(cards.nth(1)).toContainText('Vault Guardian');
	await expect(cards.nth(0)).toContainText('MCap:');
});

test('direct $SAFEST token page opens in Sell-Only mode with buying disabled', async ({ page }) => {
	await installMocks(page);
	await page.goto('/token/8453/' + SAFEST_TOKEN);
	await expect(page.getByTestId('delisted-token-banner')).toBeVisible();
	await expect(page.getByTestId('sell-only-banner')).toBeVisible();
	await expect(page.getByTestId('buy-tab-btn')).toHaveCount(0);
	await expect(page.getByTestId('sell-tab-btn')).toBeVisible();
	await expect(page.getByTestId('trade-submit-btn')).toContainText('Approve & Sell SAFEST');
});

test('sell and buy presets only fill the amount and never disable the submit button', async ({ page }) => {
	await installMocks(page);
	await page.goto('/token/8453/' + PREGRAD_TOKEN);
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();

	const buyInput = page.locator('input[inputmode="decimal"]').first();
	await page.getByTestId('buy-preset-0.005').click();
	await expect(buyInput).toHaveValue('0.005');
	await page.getByTestId('buy-preset-0.01').click();
	await expect(buyInput).toHaveValue('0.01');
	await expect(page.getByTestId('buy-preset-max')).toBeVisible();

	await page.getByRole('button', { name: /^Sell / }).first().click();
	const sellInput = page.locator('input[inputmode="decimal"]').first();
	const submit = page.getByRole('button', { name: /Approve & Sell/ });
	await page.getByTestId('sell-preset-50').click();
	await expect(sellInput).toHaveValue('1000000');
	await page.getByTestId('sell-preset-25').click();
	await expect(sellInput).toHaveValue('500000');
	await page.getByTestId('sell-preset-max').click();
	const maxVal = Number(await sellInput.inputValue());
	expect(maxVal).toBeGreaterThan(0);
	expect(maxVal).toBeLessThanOrEqual(2_000_000);
	await expect(submit).toBeEnabled();
});
