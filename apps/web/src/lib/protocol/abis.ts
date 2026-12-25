// apps/web/src/lib/protocol/abis.ts
import type { Abi, Address } from 'viem';

import autonomousTreasuryJson from '../../../../../packages/contracts/abi/AutonomousTreasury.json';
import bondingCurveJson from '../../../../../packages/contracts/abi/BondingCurve.json';
import boostVaultJson from '../../../../../packages/contracts/abi/BoostVault.json';
import ctoGovernorJson from '../../../../../packages/contracts/abi/CTOGovernor.json';
import feeDisbursementJson from '../../../../../packages/contracts/abi/FeeDisbursementContract.json';
import safeSuperHookJson from '../../../../../packages/contracts/abi/SafeSuperHook.json';
import safeSuperTokenJson from '../../../../../packages/contracts/abi/SafeSuperToken.json';
import siblingRegistryJson from '../../../../../packages/contracts/abi/SiblingRegistry.json';
import tokenFactoryJson from '../../../../../packages/contracts/abi/TokenFactory.json';
import uniswapV2AdapterJson from '../../../../../packages/contracts/abi/UniswapV2Adapter.json';
import uniswapV4AdapterJson from '../../../../../packages/contracts/abi/UniswapV4Adapter.json';
import baseSepoliaManifestJson from '../../../../../packages/contracts/deployments/84532.json';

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
	};
	salts: Record<string, `0x${string}`>;
}

export const BASE_SEPOLIA_MANIFEST = baseSepoliaManifestJson as DeploymentManifest;

export const DEPLOYED_MANIFESTS: Record<number, DeploymentManifest> = {
	[BASE_SEPOLIA_MANIFEST.chainId]: BASE_SEPOLIA_MANIFEST
};
