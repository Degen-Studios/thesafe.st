// apps/web/tests/unit/submission-kit.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import {
	buildSubmissionKit,
	formatSubmissionKitPlainText,
	type SubmissionKitInput
} from '../../src/lib/protocol/submissionKit.ts';

const CHECKSUMMED = '0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D';
const LOWERCASE = CHECKSUMMED.toLowerCase();

function baseInput(overrides: Partial<SubmissionKitInput> = {}): SubmissionKitInput {
	return {
		chainId: 8453,
		tokenAddress: CHECKSUMMED,
		name: 'Degen Coin',
		symbol: 'DGN',
		...overrides
	};
}

describe('buildSubmissionKit', () => {
	it('returns one kit each for GeckoTerminal, Basescan, and Blockscout in order', () => {
		const kits = buildSubmissionKit(baseInput());
		assert.deepEqual(
			kits.map((kit) => kit.platform),
			['GeckoTerminal', 'Basescan', 'Blockscout']
		);
	});

	it('checksums the contract address with EIP-55, even from lowercase input', () => {
		for (const input of [baseInput({ tokenAddress: LOWERCASE }), baseInput()]) {
			const kits = buildSubmissionKit(input);
			for (const kit of kits) {
				const field = kit.fields.find((f) => f.label === 'Token address');
				assert.ok(field, `missing address field in ${kit.platform}`);
				assert.equal(field.value, CHECKSUMMED);
			}
		}
	});

	it('falls back to the trimmed input when the address cannot be checksummed', () => {
		const kits = buildSubmissionKit(baseInput({ tokenAddress: '  not-an-address  ' }));
		const field = kits[0].fields.find((f) => f.label === 'Token address');
		assert.equal(field?.value, 'not-an-address');
	});

	it('builds explorer and data-site URLs per supported chain', () => {
		const base = buildSubmissionKit(baseInput({ chainId: 8453 }));
		assert.equal(base[0].url, 'https://www.geckoterminal.com/base');
		assert.equal(base[1].url, `https://basescan.org/token/${CHECKSUMMED}`);
		assert.equal(base[2].url, null);

		const sepolia = buildSubmissionKit(baseInput({ chainId: 84532 }));
		assert.equal(sepolia[0].url, null);
		assert.equal(sepolia[1].url, `https://sepolia.basescan.org/token/${CHECKSUMMED}`);

		const robinhood = buildSubmissionKit(baseInput({ chainId: 4663 }));
		assert.equal(robinhood[0].url, null);
		assert.equal(robinhood[1].url, null);
		assert.equal(robinhood[2].url, `https://robinhoodchain.blockscout.com/token/${CHECKSUMMED}`);
	});

	it('includes optional description, website, logo, and socials across all platforms when provided', () => {
		const bare = buildSubmissionKit(baseInput());
		assert.deepEqual(
			bare[0].fields.map((f) => f.label),
			['Token address', 'Name', 'Symbol']
		);
		const rich = buildSubmissionKit(
			baseInput({
				description: 'A degen curve token.',
				website: 'https://example.com',
				logoUrl: 'https://example.com/logo.png',
				xUrl: 'https://x.com/degencoin',
				telegramUrl: 'https://t.me/degencoin'
			})
		);
		for (const kit of rich) {
			assert.deepEqual(
				kit.fields.map((f) => f.label),
				[
					'Token address',
					'Name',
					'Symbol',
					'Description',
					'Website',
					'Logo URL',
					'X (Twitter)',
					'Telegram'
				]
			);
		}
		assert.equal(rich[0].fields[3].value, 'A degen curve token.');
	});
});

describe('formatSubmissionKitPlainText', () => {
	it('renders platform, URL, note, and every field as copyable lines', () => {
		const kit = buildSubmissionKit(baseInput({ chainId: 8453, description: 'Plain copy.' }))[0];
		const text = formatSubmissionKitPlainText(kit);
		const lines = text.split('\n');
		assert.equal(lines[0], 'GeckoTerminal');
		assert.equal(lines[1], 'URL: https://www.geckoterminal.com/base');
		assert.ok(lines[2].startsWith('Note: '));
		assert.ok(lines.some((line) => line === `Token address: ${CHECKSUMMED}`));
		assert.ok(lines.some((line) => line === 'Name: Degen Coin'));
		assert.ok(lines.some((line) => line === 'Symbol: DGN'));
		assert.ok(lines.some((line) => line === 'Description: Plain copy.'));
	});

	it('omits the URL line when the platform has no URL for the chain', () => {
		const kit = buildSubmissionKit(baseInput({ chainId: 4663 }))[0];
		const text = formatSubmissionKitPlainText(kit);
		assert.doesNotMatch(text, /^URL:/m);
	});

	it('contains no em or en dashes in any rendered kit', () => {
		const kits = buildSubmissionKit(baseInput({ chainId: 4663, website: 'https://x.com' }));
		for (const kit of kits) {
			assert.doesNotMatch(formatSubmissionKitPlainText(kit), /[\u2013\u2014]/);
		}
	});
});