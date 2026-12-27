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

export const BASE_MAINNET_MANIFEST = baseMainnetManifestJson as DeploymentManifest;
export const ROBINHOOD_MANIFEST = robinhoodManifestJson as DeploymentManifest;
export const BASE_SEPOLIA_MANIFEST = baseSepoliaManifestJson as DeploymentManifest;

function loadDeployedManifests(): Record<number, DeploymentManifest> {
	const manifests: Record<number, DeploymentManifest> = {
		[BASE_MAINNET_MANIFEST.chainId]: BASE_MAINNET_MANIFEST,
		[ROBINHOOD_MANIFEST.chainId]: ROBINHOOD_MANIFEST,
		[BASE_SEPOLIA_MANIFEST.chainId]: BASE_SEPOLIA_MANIFEST
	};
	const discovered =
		typeof import.meta.glob === 'function'
			? import.meta.glob<DeploymentManifest>(
					'../../../../../packages/contracts/deployments/*.json',
					{ eager: true, import: 'default' }
				)
			: ({} as Record<string, DeploymentManifest>);
	for (const candidate of Object.values(discovered)) {
		const manifest = candidate as Partial<DeploymentManifest> | undefined;
		if (manifest && typeof manifest.chainId === 'number' && manifest.contracts?.tokenFactory) {
			manifests[manifest.chainId] = manifest as DeploymentManifest;
		}
	}
	return manifests;
}

export const DEPLOYED_MANIFESTS: Record<number, DeploymentManifest> = loadDeployedManifests();
