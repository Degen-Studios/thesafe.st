// apps/web/tests/e2e/layout.spec.ts
import { expect, test, type Page } from '@playwright/test';

import { LAUNCHES_PAUSED } from '../../src/lib/protocol/launchPause.ts';

const MOCK_WALLET = '0x1111111111111111111111111111111111111111';
const SAFEST_TOKEN = '0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d';

/** Minimal EIP-6963 mock wallet that starts on Base (0x2105). */
async function installMockWallet(page: Page) {
	await page.addInitScript((account) => {
		let connected = false;
		let currentChainHex = '0x2105';
		const listeners = new Map<string, Set<(...args: unknown[]) => void>>();
		const provider = {
			isMetaMask: true,
			async request({ method, params }: { method: string; params?: unknown[] }) {
				if (method === 'eth_requestAccounts') {
					connected = true;
					return [account];
				}
				if (method === 'eth_accounts') return connected ? [account] : [];
				if (method === 'eth_chainId') return currentChainHex;
				if (method === 'wallet_switchEthereumChain') {
					const target = (params?.[0] as { chainId?: string } | undefined)?.chainId;
					if (target) currentChainHex = target;
					return null;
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
	}, MOCK_WALLET);
	await page.route('**/api/v1/events/stream', (route) =>
		route.fulfill({ status: 200, contentType: 'text/event-stream', body: '' })
	);
}

test('chain switcher keeps a stable width and the wallet controls stay put across chains', async ({
	page
}) => {
	await installMockWallet(page);
	await page.setViewportSize({ width: 1440, height: 900 });
	await page.goto('/?chain=8453');
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
	await expect(page.getByRole('button', { name: 'Disconnect' })).toBeVisible();

	const switcher = page.getByTestId('chain-switcher');
	const disconnect = page.getByRole('button', { name: 'Disconnect' });
	const banner = page.getByTestId('unaudited-beta-banner');
	const baseSwitcher = await switcher.boundingBox();
	const baseDisconnect = await disconnect.boundingBox();
	const baseBanner = await banner.boundingBox();

	await page.getByLabel('Select EVM network').selectOption('4663');
	await expect(page.getByTestId('wallet-switch')).toBeVisible();
	const rhSwitcher = await switcher.boundingBox();
	const rhDisconnect = await disconnect.boundingBox();
	const rhBanner = await banner.boundingBox();

	expect(Math.abs(rhSwitcher!.width - baseSwitcher!.width)).toBeLessThan(1);
	expect(Math.abs(rhDisconnect!.x - baseDisconnect!.x)).toBeLessThan(1);
	expect(Math.abs(rhBanner!.y - baseBanner!.y)).toBeLessThan(1);
});

test('token page shows one TLDR, a copy contract address button, and stable chain tag layout', async ({
	page
}) => {
	await page.setViewportSize({ width: 1440, height: 900 });
	const positions: number[] = [];
	for (const chainId of [8453, 4663]) {
		await page.goto(`/token/${chainId}/${SAFEST_TOKEN}`);
		await expect(page.getByTestId('tldr-panel')).toHaveCount(1);
		const copy = page.getByTestId('copy-contract-address');
		await expect(copy).toBeVisible();
		await expect(copy).toContainText('CA:');
		const venue = page.locator('span.badge', { hasText: /^Uniswap V[24]$/ }).first();
		positions.push((await venue.boundingBox())!.x);
	}
	expect(Math.abs(positions[0] - positions[1])).toBeLessThan(1);
});

test('TLDR detail text lines up with the row title and opening one row closes the others', async ({
	page
}) => {
	await page.goto('/?chain=8453');
	const tldr = page.getByTestId('tldr-panel').first();
	const buttons = tldr.locator('button[aria-expanded]');
	await buttons.nth(0).click();
	await buttons.nth(2).click();
	await expect(tldr.locator('button[aria-expanded="true"]')).toHaveCount(1);
	const diff = await tldr.evaluate((el) => {
		const btn = el.querySelector('button[aria-expanded="true"]')!;
		const detail = btn.parentElement!.querySelector('span[id^="tldr-detail"]:not([hidden])')!;
		const titleRange = document.createRange();
		titleRange.selectNodeContents(btn.querySelector('span')!);
		const detailRange = document.createRange();
		detailRange.selectNodeContents(detail);
		return detailRange.getClientRects()[0].left - titleRange.getClientRects()[0].left;
	});
	expect(Math.abs(diff)).toBeLessThan(1);
	await expect(tldr.locator('circle')).toHaveCount(0);
});

test('launch review requires all three acknowledgements and resets them after an edit', async ({
	page
}) => {
	test.skip(LAUNCHES_PAUSED, 'New launches are paused while v1.1 curve upgrades are finalized');
	await installMockWallet(page);
	await page.goto('/launch?chain=8453');
	await page.getByRole('button', { name: 'Connect Wallet' }).first().click();
	const inputs = page.locator('form input[type="text"]');
	await inputs.nth(0).fill('Example Token');
	await inputs.nth(1).fill('EXMPL');
	await page.locator('form button[type="submit"]').click();

	const review = page.getByTestId('launch-review');
	await expect(review).toBeVisible();
	await expect(review.getByTestId('tldr-panel')).toHaveCount(1);
	const confirm = review.getByRole('button', { name: 'Confirm and sign in wallet' });
	await expect(confirm).toBeDisabled();
	await page.getByTestId('launch-review-ack-1').locator('input').check({ force: true });
	await page.getByTestId('launch-review-ack-2').locator('input').check({ force: true });
	await expect(confirm).toBeDisabled();
	await page.getByTestId('launch-review-ack-3').locator('input').check({ force: true });
	await expect(confirm).toBeEnabled();
	// The enabled state must also be visible once the color transition settles:
	// solid primary green, not the dim disabled background.
	await expect
		.poll(() => confirm.evaluate((el) => getComputedStyle(el).backgroundColor))
		.toBe('rgb(16, 185, 129)');
	for (const i of [1, 2, 3]) {
		const box = page.getByTestId(`launch-review-ack-${i}`);
		await expect(box.locator('input')).toBeChecked();
		// Square checkbox with a visible checkmark when checked.
		const visual = page.getByTestId(`launch-review-ack-${i}-box`);
		await expect(visual).toHaveAttribute('data-checked', 'true');
		await expect(visual.locator('svg')).toHaveCount(1);
		const radius = await visual.evaluate((el) => parseFloat(getComputedStyle(el).borderRadius));
		expect(radius).toBeLessThanOrEqual(6);
	}

	// Unchecking any single box disables the button again and hides that checkmark.
	for (const i of [1, 2, 3]) {
		const input = page.getByTestId(`launch-review-ack-${i}`).locator('input');
		await input.uncheck({ force: true });
		await expect(confirm).toBeDisabled();
		await expect(page.getByTestId(`launch-review-ack-${i}-box`).locator('svg')).toHaveCount(0);
		await input.check({ force: true });
		await expect(confirm).toBeEnabled();
	}

	// Clicking the statement text toggles its checkbox (whole row is clickable).
	await page.getByTestId('launch-review-ack-2').locator('span').last().click();
	await expect(page.getByTestId('launch-review-ack-2').locator('input')).not.toBeChecked();
	await expect(confirm).toBeDisabled();
	await page.getByTestId('launch-review-ack-2').locator('span').last().click();
	await expect(confirm).toBeEnabled();

	// Keyboard: Space toggles a focused checkbox, and focus is shown on the square.
	const third = page.getByTestId('launch-review-ack-3').locator('input');
	await third.focus();
	await page.keyboard.press('Tab');
	await page.keyboard.press('Shift+Tab');
	await expect(third).toBeFocused();
	const outline = await page
		.getByTestId('launch-review-ack-3-box')
		.evaluate((el) => {
			const cs = getComputedStyle(el);
			return { style: cs.outlineStyle, width: parseFloat(cs.outlineWidth) };
		});
	expect(outline.style).not.toBe('none');
	expect(outline.width).toBeGreaterThanOrEqual(2);
	await page.keyboard.press('Space');
	await expect(third).not.toBeChecked();
	await expect(confirm).toBeDisabled();
	await page.keyboard.press('Space');
	await expect(third).toBeChecked();
	await expect(confirm).toBeEnabled();

	await inputs.nth(1).fill('EXMPL2');
	await expect(review).toHaveCount(0);
	await page.locator('form button[type="submit"]').click();
	await expect(review).toBeVisible();
	for (const i of [1, 2, 3]) {
		await expect(page.getByTestId(`launch-review-ack-${i}`).locator('input')).not.toBeChecked();
	}
	await expect(confirm).toBeDisabled();
});
