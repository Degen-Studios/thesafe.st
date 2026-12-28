// apps/web/tests/unit/manifests.test.ts
import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import {
	ALL_DEPLOYED_MANIFESTS,
	DEPLOYED_MANIFESTS,
	getChainManifests,
	MIGRATION_DEPLOYMENTS,
	parseManifestFilename,
	resolveChainManifests,
	type DeploymentManifest,
	type MigrationDeploymentManifest
} from '../../src/lib/protocol/abis.ts';

const FACTORY_V1 = '0x26bcc26C65E62Abade2b582d6DC03DF43e096Ea1';
const REGISTRY_V1 = '0x936EF18c1B983689503d39d009CBD50F2b040c8a';
const FACTORY_V11 = '0x1111111111111111111111111111111111111111';
const REGISTRY_V11 = '0x2222222222222222222222222222222222222222';

function manifestFor(chainId: number, tokenFactory: string, siblingRegistry: string): Partial<DeploymentManifest> {
	return {
		chainId,
		deployedAtBlock: 75708292,
		contracts: {
			tokenFactory,
			siblingRegistry
		} as DeploymentManifest['contracts']
	};
}

const V1_ENTRY: readonly [string, Partial<DeploymentManifest> | undefined] = [
	'packages/contracts/deployments/8453.json',
	manifestFor(8453, FACTORY_V1, REGISTRY_V1)
];
const V11_ENTRY: readonly [string, Partial<DeploymentManifest> | undefined] = [
	'packages/contracts/deployments/v1.1-8453.json',
	manifestFor(8453, FACTORY_V11, REGISTRY_V11)
];
const MIGRATION_PAYLOAD: MigrationDeploymentManifest = {
	chainId: 8453,
	v1Token: '0x3333333333333333333333333333333333333333',
	migrationVault: '0x4444444444444444444444444444444444444444',
	v11Token: '0x5555555555555555555555555555555555555555'
};
const MIGRATION_ENTRY = [
	'packages/contracts/deployments/safest-v1.1-migration-8453.json',
	MIGRATION_PAYLOAD as unknown as Partial<DeploymentManifest> | undefined
] as const;

describe('parseManifestFilename', () => {
	it('parses legacy v1 manifests as version v1 with sortKey [1, 0]', () => {
		assert.deepEqual(parseManifestFilename('8453.json'), {
			chainId: 8453,
			version: 'v1',
			sortKey: [1, 0]
		});
		assert.deepEqual(parseManifestFilename('packages/contracts/deployments/4663.json'), {
			chainId: 4663,
			version: 'v1',
			sortKey: [1, 0]
		});
	});

	it('parses versioned manifests into a dotted version and [major, minor] sortKey', () => {
		assert.deepEqual(parseManifestFilename('v1.1-8453.json'), {
			chainId: 8453,
			version: 'v1.1',
			sortKey: [1, 1]
		});
		assert.deepEqual(parseManifestFilename('v2.0-4663.json'), {
			chainId: 4663,
			version: 'v2.0',
			sortKey: [2, 0]
		});
		assert.deepEqual(
			parseManifestFilename('../../../../../packages/contracts/deployments/v1.1-8453.json'),
			{ chainId: 8453, version: 'v1.1', sortKey: [1, 1] }
		);
	});

	it('ignores migration records and non-manifest paths', () => {
		assert.equal(parseManifestFilename('safest-v1.1-migration-8453.json'), null);
		assert.equal(
			parseManifestFilename('packages/contracts/deployments/safest-v1.1-migration-8453.json'),
			null
		);
		assert.equal(parseManifestFilename('README.md'), null);
		assert.equal(parseManifestFilename('manifest.json'), null);
		assert.equal(parseManifestFilename('v1.json'), null);
		assert.equal(parseManifestFilename('8453'), null);
		assert.equal(parseManifestFilename(''), null);
	});
});

describe('resolveChainManifests', () => {
	it('promotes v1.1 to primary regardless of input order and keeps [v1.1, v1]', () => {
		const forward = resolveChainManifests([V1_ENTRY, V11_ENTRY, MIGRATION_ENTRY]);
		const reversed = resolveChainManifests([MIGRATION_ENTRY, V11_ENTRY, V1_ENTRY]);

		for (const resolved of [forward, reversed]) {
			assert.equal(resolved.primary[8453].protocolVersion, 'v1.1');
			assert.equal(resolved.primary[8453].contracts.tokenFactory, FACTORY_V11);
			assert.equal(resolved.all[8453].length, 2);
			assert.equal(resolved.all[8453][0].protocolVersion, 'v1.1');
			assert.equal(resolved.all[8453][0].contracts.siblingRegistry, REGISTRY_V11);
			assert.equal(resolved.all[8453][1].protocolVersion, 'v1');
			assert.equal(resolved.all[8453][1].contracts.siblingRegistry, REGISTRY_V1);
			assert.equal(resolved.primary[8453], resolved.all[8453][0]);
		}

		assert.deepEqual(forward, reversed);
	});

	it('ignores migration files and chainId mismatches, and dedupes identical deployments', () => {
		const mismatched: readonly [string, Partial<DeploymentManifest> | undefined] = [
			'packages/contracts/deployments/v1.1-4663.json',
			manifestFor(8453, FACTORY_V11, REGISTRY_V11)
		];
		const duplicate: readonly [string, Partial<DeploymentManifest> | undefined] = [
			'seeds/8453.json',
			manifestFor(8453, FACTORY_V1.toLowerCase(), REGISTRY_V1.toLowerCase())
		];
		const resolved = resolveChainManifests([
			V1_ENTRY,
			V11_ENTRY,
			MIGRATION_ENTRY,
			mismatched,
			duplicate
		]);

		// The migration file is not a launch manifest and the mismatched chainId is skipped.
		assert.equal(resolved.all[8453].length, 2);
		assert.equal(resolved.all[4663], undefined);
		// Case-insensitive factory/registry dedupe collapses the duplicate seed.
		assert.equal(resolved.all[8453].filter((m) => m.protocolVersion === 'v1').length, 1);
		assert.equal(resolved.primary[8453].protocolVersion, 'v1.1');
	});

	it('skips entries without factory or registry contracts', () => {
		const noFactory = [
			'packages/contracts/deployments/v1.1-8453.json',
			{ chainId: 8453, contracts: { siblingRegistry: REGISTRY_V11 } } as unknown as Partial<DeploymentManifest>
		] as const;
		const noRegistry = [
			'packages/contracts/deployments/8453.json',
			{ chainId: 8453, contracts: { tokenFactory: FACTORY_V1 } } as unknown as Partial<DeploymentManifest>
		] as const;
		const resolved = resolveChainManifests([noFactory, noRegistry]);
		assert.equal(resolved.all[8453], undefined);
		assert.equal(resolved.primary[8453], undefined);
	});
});

describe('checked-in deployment manifests', () => {
	it('loads the static Base, Robinhood, and Base Sepolia manifests cleanly', () => {
		assert.equal(DEPLOYED_MANIFESTS[8453]?.chainId, 8453);
		assert.equal(DEPLOYED_MANIFESTS[4663]?.chainId, 4663);
		assert.equal(DEPLOYED_MANIFESTS[84532]?.chainId, 84532);
		for (const chainId of [8453, 4663, 84532]) {
			const manifest = DEPLOYED_MANIFESTS[chainId];
			assert.ok(manifest.contracts.tokenFactory, `missing tokenFactory for chain ${chainId}`);
			assert.ok(manifest.contracts.siblingRegistry, `missing siblingRegistry for chain ${chainId}`);
			assert.equal(manifest.protocolVersion, 'v1');
			assert.equal(ALL_DEPLOYED_MANIFESTS[chainId].length, 1);
			assert.equal(ALL_DEPLOYED_MANIFESTS[chainId][0], manifest);
		}
	});

	it('getChainManifests returns newest-first lists and [] for unknown chains', () => {
		const base = getChainManifests(8453);
		assert.ok(base.length >= 1);
		assert.equal(base[0], DEPLOYED_MANIFESTS[8453]);
		for (const manifest of base) {
			assert.equal(manifest.chainId, 8453);
			assert.ok(manifest.protocolVersion);
		}
		assert.deepEqual(getChainManifests(31337), []);
	});

	it('exposes MIGRATION_DEPLOYMENTS as a validated record keyed by chain id', () => {
		assert.equal(typeof MIGRATION_DEPLOYMENTS, 'object');
		for (const [chainIdKey, deployment] of Object.entries(MIGRATION_DEPLOYMENTS)) {
			assert.equal(deployment.chainId, Number(chainIdKey));
			assert.ok(deployment.v1Token, `missing v1Token on chain ${chainIdKey}`);
			assert.ok(deployment.migrationVault, `missing migrationVault on chain ${chainIdKey}`);
			assert.ok(deployment.v11Token, `missing v11Token on chain ${chainIdKey}`);
		}
	});
});