// apps/web/tests/e2e/creator-salt-mask.spec.ts
import { expect, test, type Page } from '@playwright/test';

const MOCK_WALLET = '0x1111111111111111111111111111111111111111';
const CREATOR_TOKEN = '0x2222222222222222222222222222222222222222';
const NOW_SEC = Math.floor(Date.now() / 1000);

const CREATOR_LAUNCH = {
	chain_id: 8453,
	launch_id: '0x' + 'aa'.repeat(32),
	token: CREATOR_TOKEN,
	name: 'Creator Salt Probe',
	symbol: 'CSP',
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
	volume_eth: '0',
	trade_count: 0,
	deployed_block: 100,
	deployed_timestamp: NOW_SEC - 3 * 86_400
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
				// Match the mocked launch chain (8453) so the panel shows the wallet UI.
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

	await page.route('**/health', (route) => route.fulfill(json({ status: 'ok', database: 'connected' })));
	await page.route('**/api/v1/chains', (route) => route.fulfill(json({ chains: [] })));
	await page.route('**/api/v1/events/stream', (route) =>
		route.fulfill({ status: 200, contentType: 'text/event-stream', body: '' })
	);
	await page.route(/\/api\/v1\/launches(\?.*)?$/, (route) =>
		route.fulfill(json({ launches: [CREATOR_LAUNCH], count: 1 }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/trades$/i, (route) =>
		route.fulfill(json({ trades: [] }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/wallet\//i, (route) =>
		route.fulfill(
			json({
				chainId: 8453,
				token: CREATOR_TOKEN,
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
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+$/i, (route) =>
		route.fulfill(
			json({
				launch: CREATOR_LAUNCH,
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

async function openPrivacyComposer(page: Page) {
	await page.goto(`/token/8453/${CREATOR_TOKEN}`);
	await expect(page.getByTestId('creator-update-composer')).toBeVisible();
	await page.getByLabel('Social proof channel').selectOption('x');
	await page.getByLabel('Keep Social Handle Private').check();
	return {
		input: page.getByTestId('creator-private-salt-input'),
		toggle: page.getByTestId('toggle-creator-private-salt')
	};
}

test('privacy salt input renders masked with toggle and preserves value across show and hide', async ({
	page
}) => {
	await installMocks(page);
	const { input, toggle } = await openPrivacyComposer(page);
	await expect(input).toBeVisible();

	// The salt field starts masked with privacy-safe attributes.
	await expect(input).toHaveAttribute('type', 'password');
	await expect(input).toHaveAttribute('autocomplete', 'off');
	await expect(input).toHaveAttribute('aria-label', 'Optional secret passphrase (salt)');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
	await expect(toggle).toHaveText('Show');

	// The private handle input stays a plain text field with its own label.
	await expect(page.getByLabel('Social handle (hidden on-chain)')).toHaveAttribute(
		'type',
		'text'
	);

	// Typing keeps the field masked.
	await input.fill('creator-salt-123');
	await expect(input).toHaveAttribute('type', 'password');
	await expect(input).toHaveValue('creator-salt-123');

	// Show reveals the value without clearing it.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'text');
	await expect(toggle).toHaveAttribute('aria-pressed', 'true');
	await expect(toggle).toHaveText('Hide');
	await expect(input).toHaveValue('creator-salt-123');

	// Hide masks it again and the value survives.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'password');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
	await expect(toggle).toHaveText('Show');
	await expect(input).toHaveValue('creator-salt-123');
});

test('revealed salt re-masks on privacy toggle, mode switch, and channel change', async ({ page }) => {
	await installMocks(page);
	const { input, toggle } = await openPrivacyComposer(page);
	await input.fill('creator-salt-123');

	// Reveal first so every re-mask below starts from a visible secret.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'text');

	// Toggling Keep Social Handle Private off and back on re-masks the salt.
	await page.getByLabel('Keep Social Handle Private').uncheck();
	await expect(input).toHaveCount(0);
	await page.getByLabel('Keep Social Handle Private').check();
	await expect(input).toHaveAttribute('type', 'password');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
	await expect(toggle).toHaveText('Show');

	// Revealing again, then switching to Direct On-Chain Note and back to Standard Post re-masks.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'text');
	await page.getByRole('button', { name: 'Direct On-Chain Note' }).click();
	await page.getByRole('button', { name: 'Standard Post' }).click();
	await expect(input).toHaveAttribute('type', 'password');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
	await expect(toggle).toHaveText('Show');

	// Revealing again, then changing the Social proof channel re-masks.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'text');
	await page.getByLabel('Social proof channel').selectOption('github');
	await expect(input).toHaveAttribute('type', 'password');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
	await expect(toggle).toHaveText('Show');
	await expect(input).toHaveValue('creator-salt-123');
});

test('plain-language panel headings and buttons keep exact on-chain function subtitles', async ({
	page
}) => {
	await installMocks(page);
	await page.goto(`/token/8453/${CREATOR_TOKEN}`);

	await expect(page.getByRole('heading', { name: 'Public Maintenance Actions' })).toBeVisible();
	const collectButton = page.getByRole('button', { name: /Collect & Split Trading Fees/ });
	await expect(collectButton).toBeVisible();
	await expect(collectButton).toContainText('FDC.collect(minEthOut=1)');

	await expect(
		page.getByRole('heading', { name: 'Creator Tools & Community Takeover' })
	).toBeVisible();
	const withdrawButton = page.getByRole('button', { name: /Withdraw Creator Fees/ });
	await expect(withdrawButton).toBeVisible();
	await expect(withdrawButton).toContainText('FDC.withdrawCreatorEth()');
});