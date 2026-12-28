// apps/web/src/lib/protocol/abis.ts
import type { Abi, Address } from 'viem';

import autonomousTreasuryJson from '../../../../../packages/contracts/abi/AutonomousTreasury.json' with { type: 'json' };
import bondingCurveJson from '../../../../../packages/contracts/abi/BondingCurve.json' with { type: 'json' };
import boostVaultJson from '../../../../../packages/contracts/abi/BoostVault.json' with { type: 'json' };
import burnToClaimMigrationJson from '../../../../../packages/contracts/abi/BurnToClaimMigration.json' with { type: 'json' };
import ctoGovernorJson from '../../../../../packages/contracts/abi/CTOGovernor.json' with { type: 'json' };
import feeDisbursementJson from '../../../../../packages/contracts/abi/FeeDisbursementContract.json' with { type: 'json' };
import safeSuperHookJson from '../../../../../packages/contracts/abi/SafeSuperHook.json' with { type: 'json' };
import safeSuperTokenJson from '../../../../../packages/contracts/abi/SafeSuperToken.json' with { type: 'json' };
import siblingRegistryJson from '../../../../../packages/contracts/abi/SiblingRegistry.json' with { type: 'json' };
import tokenFactoryJson from '../../../../../packages/contracts/abi/TokenFactory.json' with { type: 'json' };
import uniswapV2AdapterJson from '../../../../../packages/contracts/abi/UniswapV2Adapter.json' with { type: 'json' };
import uniswapV4AdapterJson from '../../../../../packages/contracts/abi/UniswapV4Adapter.json' with { type: 'json' };
import baseMainnetManifestJson from '../../../../../packages/contracts/deployments/8453.json' with { type: 'json' };
import robinhoodManifestJson from '../../../../../packages/contracts/deployments/4663.json' with { type: 'json' };
import baseSepoliaManifestJson from '../../../../../packages/contracts/deployments/84532.json' with { type: 'json' };

export const ABIS = {
	tokenFactory: tokenFactoryJson as Abi,
	siblingRegistry: siblingRegistryJson as Abi,
	safeSuperToken: safeSuperTokenJson as Abi,
	bondingCurve: bondingCurveJson as Abi,
	safeSuperHook: safeSuperHookJson as Abi,
	uniswapV4Adapter: uniswapV4AdapterJson as Abi,
	uniswapV2Adapter: uniswapV2AdapterJson as Abi,
	feeDisbursement: feeDisbursementJson as Abi,
	autonomousTreasury: autonomousTreasuryJson as Abi,
	boostVault: boostVaultJson as Abi,
	burnToClaimMigration: burnToClaimMigrationJson as Abi,
	ctoGovernor: ctoGovernorJson as Abi
} as const;

export interface DeploymentManifest {
	chainId: number;
	/** Protocol version tag assigned from the manifest filename (e.g. 'v1', 'v1.1'). */
	protocolVersion?: string;
	deployedAtBlock: number;
	arachnidCreate2: Address;
	platformTreasury: Address;
	bootstrapper: Address;
	chainConfig: {
		poolManager: Address;
		positionManager: Address;
		v2Factory: Address;
		v2Router: Address;
		weth: Address;
		openingPerBlockCapBps: number;
	};
	contracts: {
		tokenDeployer: Address;
		curveDeployer: Address;
		adapterDeployer: Address;
		treasuryDeployer: Address;
		governanceDeployer: Address;
		tokenFactory: Address;
		siblingRegistry: Address;
		safeSuperHook: Address;
		migrationDeployer?: Address;
	};
	salts: Record<string, `0x${string}`>;
}

/** Checked-in v1 to v1.1 migration deployment record (safest-v1.1-migration-<chainId>.json). */
export interface MigrationDeploymentManifest {
	chainId: number;
	v1Token: Address;
	migrationVault: Address;
	v11Token: Address;
}

export const BASE_MAINNET_MANIFEST = baseMainnetManifestJson as DeploymentManifest;
export const ROBINHOOD_MANIFEST = robinhoodManifestJson as DeploymentManifest;
export const BASE_SEPOLIA_MANIFEST = baseSepoliaManifestJson as DeploymentManifest;

export interface ParsedManifestFilename {
	readonly chainId: number;
	readonly version: string;
	readonly sortKey: readonly [number, number];
}

/**
 * Parses a deployment manifest path or filename into its chain id, protocol
 * version, and numeric sort key.
 * - `<digits>.json` is the legacy v1 manifest (e.g. `8453.json`).
 * - `v<major>.<minor>-<digits>.json` is a versioned manifest (e.g. `v1.1-8453.json`).
 * - Any other file (e.g. `safest-v1.1-migration-8453.json`) is not a launch
 *   manifest and parses to null.
 */
export function parseManifestFilename(pathOrName: string): ParsedManifestFilename | null {
	const basename = pathOrName.slice(pathOrName.lastIndexOf('/') + 1);
	const legacy = /^(\d+)\.json$/.exec(basename);
	if (legacy) {
		return { chainId: Number(legacy[1]), version: 'v1', sortKey: [1, 0] };
	}
	const versioned = /^v(\d+)\.(\d+)-(\d+)\.json$/.exec(basename);
	if (versioned) {
		const major = Number(versioned[1]);
		const minor = Number(versioned[2]);
		return {
			chainId: Number(versioned[3]),
			version: `v${major}.${minor}`,
			sortKey: [major, minor]
		};
	}
	return null;
}

export interface ResolvedChainManifests {
	/** Newest manifest per chain (the active launch factory for that chain). */
	readonly primary: Record<number, DeploymentManifest>;
	/** Every valid manifest per chain, newest-first by protocol version. */
	readonly all: Record<number, readonly DeploymentManifest[]>;
}

interface ManifestCandidate {
	readonly manifest: DeploymentManifest;
	readonly sortKey: readonly [number, number];
	readonly path: string;
}

/**
 * Groups manifest JSON entries by chain, stamps each manifest with the
 * protocol version parsed from its filename, drops duplicates keyed by
 * (chainId, tokenFactory, siblingRegistry), and sorts each chain newest-first
 * by sort key so the result is deterministic regardless of input order.
 * Entries with a non-matching filename, a chainId that disagrees with the
 * filename, or missing factory/registry contracts are skipped.
 */
export function resolveChainManifests(
	entries: Iterable<readonly [string, Partial<DeploymentManifest> | undefined]>
): ResolvedChainManifests {
	const byChain = new Map<number, ManifestCandidate[]>();
	const seen = new Set<string>();

	for (const [path, raw] of entries) {
		const parsed = parseManifestFilename(path);
		const manifest = raw as Partial<DeploymentManifest> | undefined;
		if (!parsed || !manifest) continue;
		if (manifest.chainId !== parsed.chainId) continue;
		const tokenFactory = manifest.contracts?.tokenFactory;
		const siblingRegistry = manifest.contracts?.siblingRegistry;
		if (!tokenFactory || !siblingRegistry) continue;

		const dedupeKey = `${parsed.chainId}:${tokenFactory.toLowerCase()}:${siblingRegistry.toLowerCase()}`;
		if (seen.has(dedupeKey)) continue;
		seen.add(dedupeKey);

		const copy = { ...(manifest as DeploymentManifest), protocolVersion: parsed.version };
		const candidates = byChain.get(parsed.chainId);
		if (candidates) {
			candidates.push({ manifest: copy, sortKey: parsed.sortKey, path });
		} else {
			byChain.set(parsed.chainId, [{ manifest: copy, sortKey: parsed.sortKey, path }]);
		}
	}

	const primary: Record<number, DeploymentManifest> = {};
	const all: Record<number, readonly DeploymentManifest[]> = {};
	for (const [chainId, candidates] of byChain) {
		const sorted = [...candidates].sort((a, b) => {
			if (a.sortKey[0] !== b.sortKey[0]) return b.sortKey[0] - a.sortKey[0];
			if (a.sortKey[1] !== b.sortKey[1]) return b.sortKey[1] - a.sortKey[1];
			if (a.path === b.path) return 0;
			return a.path < b.path ? -1 : 1;
		});
		all[chainId] = sorted.map((candidate) => candidate.manifest);
		primary[chainId] = sorted[0].manifest;
	}
	return { primary, all };
}

/** Eagerly globs deployment JSON files, returning [] outside Vite (e.g. Node unit tests). */
function loadChainManifests(): ResolvedChainManifests {
	// Static seeds keep Node unit tests (without Vite globs) loading the checked-in manifests.
	const seeded: Array<readonly [string, Partial<DeploymentManifest> | undefined]> = [
		['packages/contracts/deployments/8453.json', baseMainnetManifestJson as Partial<DeploymentManifest>],
		['packages/contracts/deployments/4663.json', robinhoodManifestJson as Partial<DeploymentManifest>],
		['packages/contracts/deployments/84532.json', baseSepoliaManifestJson as Partial<DeploymentManifest>]
	];
	// Vite needs the literal glob pattern for static analysis, so it is inlined here.
	// Versioned files (v1.1-8453.json) coexist with legacy files (8453.json).
	const discovered =
		typeof import.meta.glob === 'function'
			? Object.entries(
					import.meta.glob<Partial<DeploymentManifest>>(
						'../../../../../packages/contracts/deployments/*.json',
						{ eager: true, import: 'default' }
					)
				)
			: [];
	return resolveChainManifests([...seeded, ...discovered]);
}

const resolvedManifests = loadChainManifests();

/** Active (newest-version) launch manifest per chain. */
export const DEPLOYED_MANIFESTS: Record<number, DeploymentManifest> = resolvedManifests.primary;
/** Every valid launch manifest per chain, newest-first. */
export const ALL_DEPLOYED_MANIFESTS: Record<number, readonly DeploymentManifest[]> =
	resolvedManifests.all;

/** Returns all manifests for a chain, newest protocol version first ([] when the chain has none). */
export function getChainManifests(chainId: number): readonly DeploymentManifest[] {
	return ALL_DEPLOYED_MANIFESTS[chainId] ?? [];
}

function loadMigrationDeployments(): Readonly<Record<number, MigrationDeploymentManifest>> {
	const deployments: Record<number, MigrationDeploymentManifest> = {};
	if (typeof import.meta.glob !== 'function') return deployments;
	const discovered = import.meta.glob(
		'../../../../../packages/contracts/deployments/safest-v1.1-migration-*.json',
		{ eager: true, import: 'default' }
	);
	for (const [, raw] of Object.entries(discovered)) {
		const candidate = raw as Partial<MigrationDeploymentManifest> | undefined;
		if (!candidate) continue;
		const { chainId, v1Token, migrationVault, v11Token } = candidate;
		if (typeof chainId !== 'number') continue;
		if (!v1Token || !migrationVault || !v11Token) continue;
		deployments[chainId] = { chainId, v1Token, migrationVault, v11Token };
	}
	return deployments;
}

/** v1 to v1.1 migration deployments keyed by chain id (empty until migration manifests are checked in). */
export const MIGRATION_DEPLOYMENTS: Readonly<Record<number, MigrationDeploymentManifest>> =
	loadMigrationDeployments();