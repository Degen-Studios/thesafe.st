// apps/web/tests/unit/wallet-chain.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import { parseWalletChainId, walletNeedsChainSwitch } from '../../src/lib/protocol/walletChain.ts';

describe('parseWalletChainId', () => {
	it('parses 0x-prefixed hex strings', () => {
		assert.equal(parseWalletChainId('0x2105'), 8453);
		assert.equal(parseWalletChainId('0x14a34'), 84532);
		assert.equal(parseWalletChainId('0x1237'), 4663);
		assert.equal(parseWalletChainId(' 0X2105 '), 8453);
	});

	it('accepts numbers, bigints, and decimal strings', () => {
		assert.equal(parseWalletChainId(8453), 8453);
		assert.equal(parseWalletChainId(8453n), 8453);
		assert.equal(parseWalletChainId('8453'), 8453);
	});

	it('returns null for missing or invalid values', () => {
		for (const value of [null, undefined, '', '0x', 'abc', '0xzz', -1, 0, 1.5, Number.NaN, {}, '0x0']) {
			assert.equal(parseWalletChainId(value), null, String(value));
		}
	});
});

describe('walletNeedsChainSwitch', () => {
	it('is false when the wallet is on the viewed chain', () => {
		assert.equal(walletNeedsChainSwitch(true, 8453, 8453), false);
		assert.equal(walletNeedsChainSwitch(true, 8453, '8453'), false);
	});

	it('is true when a connected wallet is on a different known chain', () => {
		assert.equal(walletNeedsChainSwitch(true, 4663, 8453), true);
		assert.equal(walletNeedsChainSwitch(true, 84532, 8453), true);
	});

	it('is false when disconnected or the wallet chain is unknown', () => {
		assert.equal(walletNeedsChainSwitch(false, 4663, 8453), false);
		assert.equal(walletNeedsChainSwitch(true, null, 8453), false);
		assert.equal(walletNeedsChainSwitch(true, Number.NaN, 8453), false);
	});
});
