import { expect, test } from '@playwright/test';

test('footer links the official X account @TheSafe_st', async ({ page }) => {
	await page.goto('/');
	const link = page.getByTestId('protocol-footer').getByRole('link', { name: 'TheSafe.st on X' });
	await expect(link).toHaveAttribute('href', 'https://x.com/TheSafe_st');
	await expect(link).toHaveAttribute('rel', 'me noopener noreferrer');
	await expect(link).toHaveAttribute('target', '_blank');
	await expect(link).toHaveText('X (@TheSafe_st)');
	await expect(page.locator('link[rel="me"]')).toHaveAttribute('href', 'https://x.com/TheSafe_st');
});
