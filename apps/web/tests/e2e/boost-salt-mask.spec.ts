// apps/web/tests/e2e/boost-salt-mask.spec.ts
import { expect, test, type Page } from '@playwright/test';

const MOCK_WALLET = '0x1111111111111111111111111111111111111111';
const BOOST_TOKEN = '0x2222222222222222222222222222222222222222';
const NOW_SEC = Math.floor(Date.now() / 1000);

const BOOST_LAUNCH = {
	chain_id: 8453,
	launch_id: '0x' + 'aa'.repeat(32),
	token: BOOST_TOKEN,
	name: 'Boost Mask Probe',
	symbol: 'BMP',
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

// A committed-but-unclaimed epoch so the post-commit manual salt input renders.
const COMMITTED_COHORT = {
	epochId: 0,
	cohortBalance: '1000000000000000000',
	windowStart: String(NOW_SEC - 3600),
	windowEnd: String(NOW_SEC + 42 * 3600),
	committed: true,
	claimed: false,
	forfeited: false
};

const json = (body: unknown) => ({
	status: 200,
	contentType: 'application/json',
	body: JSON.stringify(body)
});

// Any 32-byte hex secret (0x + 64 hex chars) must never leak while masked.
const HEX_SECRET = /0x[0-9a-f]{64}/;
const MASKED_TEXT = '•'.repeat(32);

const STORAGE_KEY = `safest_boost_8453_${BOOST_TOKEN.toLowerCase()}_${MOCK_WALLET.toLowerCase()}`;
const SAVED_SALT_EPOCH_0 = '0x' + '5a'.repeat(32);
const SAVED_SALT_EPOCH_1 = '0x' + '7c'.repeat(32);
const SAVED_COMMITS = {
	'0': {
		epochId: 0,
		salt: SAVED_SALT_EPOCH_0,
		commitHash: '0x' + '11'.repeat(32),
		committedAt: NOW_SEC * 1000
	},
	'1': {
		epochId: 1,
		salt: SAVED_SALT_EPOCH_1,
		commitHash: '0x' + '22'.repeat(32),
		committedAt: NOW_SEC * 1000
	}
};

async function installMocks(page: Page, cohorts: Record<string, unknown>[] = []) {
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
							uuid: '00000000-0000-4000-8000-000000000003',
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
		route.fulfill(json({ launches: [BOOST_LAUNCH], count: 1 }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/trades$/i, (route) =>
		route.fulfill(json({ trades: [] }))
	);
	await page.route(/\/api\/v1\/launches\/\d+\/0x[0-9a-f]+\/wallet\//i, (route) =>
		route.fulfill(
			json({
				chainId: 8453,
				token: BOOST_TOKEN,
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
				cohorts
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
				launch: BOOST_LAUNCH,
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

function panelLocator(page: Page) {
	return page.locator('section').filter({ hasText: 'Holder Vault & Birthday Boost' });
}

async function connectWallet(page: Page) {
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
}

test('boost salt and commit hash preview stay masked until explicitly revealed', async ({ page }) => {
	await installMocks(page);
	await page.goto(`/token/8453/${BOOST_TOKEN}`);
	await connectWallet(page);

	const panel = panelLocator(page);
	const saltBox = page.getByTestId('boost-salt-value');
	const hashBox = page.getByTestId('boost-commit-hash-value');
	await expect(saltBox).toBeVisible();
	await expect(hashBox).toBeVisible();

	// Masked by default: no 32-byte hex secret anywhere in the vault panel.
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(hashBox).toHaveText(MASKED_TEXT);
	await expect(panel).not.toContainText(HEX_SECRET);
	await expect(page.getByTestId('toggle-boost-salt')).toHaveAttribute('aria-pressed', 'false');
	await expect(page.getByTestId('toggle-commit-hash')).toHaveAttribute('aria-pressed', 'false');

	// Show reveals only the salt; the commit hash preview stays masked.
	await page.getByTestId('toggle-boost-salt').click();
	await expect(page.getByTestId('toggle-boost-salt')).toHaveAttribute('aria-pressed', 'true');
	await expect(saltBox).toHaveText(HEX_SECRET);
	await expect(hashBox).toHaveText(MASKED_TEXT);

	// Show reveals the commit hash independently of the salt.
	await page.getByTestId('toggle-commit-hash').click();
	await expect(page.getByTestId('toggle-commit-hash')).toHaveAttribute('aria-pressed', 'true');
	await expect(hashBox).toContainText('keccak256(abi.encode(holder, 0, salt)):');
	await expect(hashBox).toContainText(HEX_SECRET);
	await expect(saltBox).toHaveText(HEX_SECRET);

	// Hiding the salt re-masks it while the hash stays revealed.
	await page.getByTestId('toggle-boost-salt').click();
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(hashBox).toContainText(HEX_SECRET);

	// Regenerate re-masks both values and produces a fresh salt.
	await page.getByTestId('toggle-boost-salt').click();
	const currentSalt = (await saltBox.textContent()) ?? '';
	expect(currentSalt).toMatch(HEX_SECRET);
	await page.getByRole('button', { name: 'Regenerate Salt' }).click();
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(hashBox).toHaveText(MASKED_TEXT);
	await page.getByTestId('toggle-boost-salt').click();
	const regeneratedSalt = (await saltBox.textContent()) ?? '';
	expect(regeneratedSalt).toMatch(HEX_SECRET);
	expect(regeneratedSalt).not.toBe(currentSalt);

	// Changing the epoch re-masks revealed values.
	await page.locator('#boost-epoch-select').fill('1');
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(hashBox).toHaveText(MASKED_TEXT);
	await expect(page.getByTestId('toggle-boost-salt')).toHaveAttribute('aria-pressed', 'false');
	await expect(page.getByTestId('toggle-commit-hash')).toHaveAttribute('aria-pressed', 'false');
	await expect(panel).not.toContainText(HEX_SECRET);
});

test('saved commit salt stays masked until revealed and re-masks on epoch switch', async ({ page }) => {
	await installMocks(page);
	await page.addInitScript(
		([key, value]) => {
			window.localStorage.setItem(key, value);
		},
		[STORAGE_KEY, JSON.stringify(SAVED_COMMITS)] as const
	);
	await page.goto(`/token/8453/${BOOST_TOKEN}`);
	await connectWallet(page);

	const panel = panelLocator(page);
	const saltBox = page.getByTestId('boost-saved-salt-value');
	const toggle = page.getByTestId('toggle-saved-salt');
	await expect(saltBox).toBeVisible();

	// Masked by default: the seeded hex salt never reaches the DOM.
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(panel).not.toContainText(SAVED_SALT_EPOCH_0);
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');

	// Show reveals the exact seeded salt.
	await toggle.click();
	await expect(toggle).toHaveAttribute('aria-pressed', 'true');
	await expect(saltBox).toHaveText(SAVED_SALT_EPOCH_0);

	// Hide masks it again.
	await toggle.click();
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(panel).not.toContainText(SAVED_SALT_EPOCH_0);

	// Reveal, then switch epochs: the revealed salt leaves the DOM and the
	// newly selected epoch starts masked; returning stays masked.
	await toggle.click();
	await expect(saltBox).toHaveText(SAVED_SALT_EPOCH_0);
	await page.locator('#boost-epoch-select').fill('1');
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(panel).not.toContainText(SAVED_SALT_EPOCH_0);
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
	await page.locator('#boost-epoch-select').fill('0');
	await expect(saltBox).toHaveText(MASKED_TEXT);
	await expect(panel).not.toContainText(SAVED_SALT_EPOCH_0);
});

test('manual commit salt input defaults to password and toggles to text', async ({ page }) => {
	await installMocks(page, [COMMITTED_COHORT]);
	await page.goto(`/token/8453/${BOOST_TOKEN}`);
	await connectWallet(page);

	const input = page.getByTestId('boost-manual-salt-input');
	const toggle = page.getByTestId('toggle-manual-salt');
	await expect(input).toBeVisible();

	// The manual salt field is a password input by default.
	await expect(input).toHaveAttribute('type', 'password');
	await expect(input).toHaveAttribute('aria-label', 'Commit salt');
	await expect(input).toHaveAttribute('placeholder', 'Paste 32-byte commit salt (0x...)');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');

	// Show switches the field to plain text.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'text');
	await expect(toggle).toHaveAttribute('aria-pressed', 'true');

	// Hide switches it back to password.
	await toggle.click();
	await expect(input).toHaveAttribute('type', 'password');
	await expect(toggle).toHaveAttribute('aria-pressed', 'false');
});