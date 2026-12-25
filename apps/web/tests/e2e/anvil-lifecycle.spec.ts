// apps/web/tests/e2e/anvil-lifecycle.spec.ts
import { expect, test } from '@playwright/test';

const TOKEN_ADDRESS = process.env.ANVIL_TOKEN_ADDRESS;
const API_URL = process.env.ANVIL_API_URL ?? 'http://127.0.0.1:18080';

test.describe('Full-lifecycle Anvil + Rust API + Web E2E', () => {
	test.skip(!TOKEN_ADDRESS, 'Set ANVIL_TOKEN_ADDRESS via scripts/verify-full-lifecycle-e2e.sh');

	test('verifies real indexed graduated V4 suite, Multicall3 telemetry, SVG chart, and CTO proposal', async ({
		page,
		request
	}) => {
		// 1. Verify live Rust API readiness, security headers, and indexed state
		const healthResp = await request.get(`${API_URL}/health`);
		expect(healthResp.status()).toBe(200);
		expect(healthResp.headers()['x-content-type-options']).toBe('nosniff');
		expect(healthResp.headers()['x-frame-options']).toBe('DENY');

		const readyResp = await request.get(`${API_URL}/health/ready`);
		expect(readyResp.status()).toBe(200);
		const readyJson = await readyResp.json();
		expect(readyJson.status).toBe('ok');
		expect(readyJson.database).toBe('connected');

		const detailResp = await request.get(`${API_URL}/api/v1/launches/31337/${TOKEN_ADDRESS}`);
		expect(detailResp.status()).toBe(200);
		const detailJson = await detailResp.json();
		expect(detailJson.launch.graduated).toBe(true);
		expect(detailJson.safety.registeredInSiblingRegistry).toBe(true);
		expect(detailJson.safety.lpSealed).toBe(true);
		expect(detailJson.live.ctoProposals.length).toBeGreaterThanOrEqual(1);
		expect(detailJson.live.ctoProposals[0].status).toBe('active');

		// 2. Verify Explorer renders the real indexed Anvil launch
		const pageErrors: Error[] = [];
		page.on('pageerror', (err) => pageErrors.push(err));

		await page.goto('/');
		await expect(page.getByText('Anvil Shield')).toBeVisible({ timeout: 15_000 });
		await expect(page.getByText('SEALED LP', { exact: true })).toBeVisible();

		// 3. Open the real graduated Token Dashboard
		await page.goto(`/token/31337/${TOKEN_ADDRESS}`);
		await expect(page.getByText('RUG-RESISTANT VERIFIED')).toBeVisible({ timeout: 15_000 });
		await expect(page.getByText('Sealed on-chain', { exact: true })).toBeVisible();
		await expect(page.getByTestId('graduated-dex-panel')).toBeVisible();

		// 4. Verify SVG chart and real indexed trades sparkline
		const chart = page.getByTestId('curve-price-chart');
		await expect(chart.locator('svg[role="img"]')).toBeVisible();
		await chart.getByRole('button', { name: /Trade Prices/i }).click();
		const tradePoints = await chart.locator('svg[role="img"] circle').count();
		expect(tradePoints).toBeGreaterThan(0);

		// 5. Verify live CTO proposal card rendered from real Multicall3 read
		const ctoCards = page.getByTestId('cto-proposal-cards');
		await expect(ctoCards).toBeVisible();
		await expect(ctoCards).toContainText('Proposal #1');
		await expect(ctoCards).toContainText('ACTIVE');

		expect(pageErrors).toEqual([]);
	});
});
