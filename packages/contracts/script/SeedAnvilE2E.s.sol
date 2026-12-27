// packages/contracts/script/SeedAnvilE2E.s.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PositionManager} from "@uniswap/v4-periphery/src/PositionManager.sol";
import {IPositionDescriptor} from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import {IWETH9} from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {SafetyConstants} from "../src/libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../src/libraries/ChainConfigLib.sol";
import {TokenFactory} from "../src/core/TokenFactory.sol";
import {SiblingRegistry} from "../src/core/SiblingRegistry.sol";
import {SafeSuperToken} from "../src/core/SafeSuperToken.sol";
import {BondingCurve} from "../src/core/BondingCurve.sol";
import {FeeDisbursementContract} from "../src/treasury/FeeDisbursementContract.sol";
import {CTOGovernor} from "../src/governance/CTOGovernor.sol";
import {DeployProtocol} from "./DeployProtocol.s.sol";
import {
    MockWETH,
    MockUniswapV2Factory,
    MockUniswapV2Router02
} from "../test/mocks/MockUniswapV2.sol";
import {V4SwapHelper} from "../test/mocks/V4SwapHelper.sol";

/// @title LocalMulticall3
/// @notice Minimal Multicall3 implementation etched at 0xcA11bde05977b3631167028862bE2a173976CA11
///         on local Anvil (31337) so safest-api live telemetry batches work offline.
contract LocalMulticall3 {
    struct Call3 {
        address target;
        bool allowFailure;
        bytes callData;
    }

    struct Result {
        bool success;
        bytes returnData;
    }

    function aggregate3(Call3[] calldata calls)
        external
        payable
        returns (Result[] memory returnData)
    {
        uint256 len = calls.length;
        returnData = new Result[](len);
        for (uint256 i = 0; i < len; i++) {
            Call3 calldata c = calls[i];
            (bool ok, bytes memory ret) = c.target.call(c.callData);
            if (!ok && !c.allowFailure) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
            returnData[i] = Result({success: ok, returnData: ret});
        }
    }

    function getCurrentBlockTimestamp() external view returns (uint256 timestamp) {
        return block.timestamp;
    }
}

/// @title BatchFunder
/// @notice Local Anvil-only helper that funds derived buyer EOAs in a single transaction.
contract BatchFunder {
    function fund(address[] calldata recipients, uint256 amountEach) external payable {
        require(msg.value == recipients.length * amountEach, "VALUE_MISMATCH");
        for (uint256 i = 0; i < recipients.length; i++) {
            (bool ok,) = recipients[i].call{value: amountEach}("");
            require(ok, "FUND_FAIL");
        }
    }
}

/// @title SeedAnvilE2E
/// @notice Local Anvil (chainId 31337) end-to-end seeder invoked by scripts/verify-full-lifecycle-e2e.sh.
///         Never broadcast on any live chain (reverts unless block.chainid == 31337).
contract SeedAnvilE2E is DeployProtocol {
    uint256 internal constant DEPLOYER_PK =
        0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address internal constant PLATFORM_TREASURY = 0x70997970C51812dc3A010C7d01b50e0d17dc79C8;
    address internal constant CREATOR_PAYOUT = 0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC;
    address internal constant CTO_CANDIDATE = 0x90F79bf6EB2c4f870365E785982E1f101E93b906;
    uint256 internal constant FUNDED_BUYERS = 150;

    error AnvilOnly();

    struct FixtureAddrs {
        address poolManager;
        address positionManager;
        address v2Factory;
        address v2Router;
        address weth;
        address v4Helper;
        address funder;
    }

    /// @notice Stage 1: Deploys V4/V2 fixtures, protocol singletons, launches Anvil Shield (ASHD),
    ///         and pre-funds deterministic E2E buyer keys.
    function deployAndLaunch() external {
        if (block.chainid != ChainConfigLib.ANVIL_LOCAL) revert AnvilOnly();

        address deployer = vm.addr(DEPLOYER_PK);
        uint256 deployBlock = block.number;

        vm.startBroadcast(DEPLOYER_PK);

        FixtureAddrs memory fx = _deployFixtures(deployer);
        DeploymentManifest memory m = deployAll(PLATFORM_TREASURY, deployer, fx.poolManager);

        TokenFactory factory = TokenFactory(m.tokenFactory);
        factory.setTestConfig(
            ChainConfigLib.ChainConfig({
                poolManager: fx.poolManager,
                positionManager: fx.positionManager,
                v2Factory: fx.v2Factory,
                v2Router: fx.v2Router,
                weth: fx.weth,
                openingPerBlockCapBps: 50
            })
        );

        bytes32 launchId = _launchAnvilShield(factory, deployer);
        _fundDerivedBuyers(BatchFunder(fx.funder));

        vm.stopBroadcast();

        SafetyConstants.LaunchRecord memory rec =
            SiblingRegistry(m.siblingRegistry).getLaunch(launchId);
        _logStage1(deployBlock, deployer, fx, m, rec);
    }

    function _deployFixtures(address deployer) internal returns (FixtureAddrs memory fx) {
        PoolManager poolManager = new PoolManager(deployer);
        MockWETH weth = new MockWETH();
        PositionManager positionManager = new PositionManager(
            IPoolManager(address(poolManager)),
            IAllowanceTransfer(address(0)),
            300_000,
            IPositionDescriptor(address(0)),
            IWETH9(address(weth))
        );
        MockUniswapV2Factory v2Factory = new MockUniswapV2Factory();
        MockUniswapV2Router02 v2Router =
            new MockUniswapV2Router02(address(v2Factory), address(weth));
        V4SwapHelper v4Helper = new V4SwapHelper(IPoolManager(address(poolManager)));
        BatchFunder funder = new BatchFunder();

        fx = FixtureAddrs({
            poolManager: address(poolManager),
            positionManager: address(positionManager),
            v2Factory: address(v2Factory),
            v2Router: address(v2Router),
            weth: address(weth),
            v4Helper: address(v4Helper),
            funder: address(funder)
        });
    }

    function _launchAnvilShield(TokenFactory factory, address deployer)
        internal
        returns (bytes32 launchId)
    {
        SafetyConstants.LaunchParams memory params = SafetyConstants.LaunchParams({
            name: "Anvil Shield",
            symbol: "ASHD",
            lockupPeriod: SafetyConstants.DEFAULT_LOCKUP,
            buyCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            sellCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            preset: SafetyConstants.CurvePreset.Micro,
            venue: SafetyConstants.VenueType.UniswapV4,
            creatorPayoutAddress: CREATOR_PAYOUT
        });

        uint256 nonce = factory.deployerNonce(deployer);
        (launchId,) =
            factory.predictSuite(deployer, nonce, params.name, params.symbol, params.venue);
        // 0.002 ETH stays safely under the 0.25% opening-phase single-tx cap on Micro preset.
        factory.launchToken{value: 0.002 ether}(params);
    }

    function _fundDerivedBuyers(BatchFunder funder) internal {
        address[] memory buyers = new address[](FUNDED_BUYERS);
        for (uint256 i = 0; i < FUNDED_BUYERS; i++) {
            buyers[i] = vm.addr(_buyerKey(i));
        }
        funder.fund{value: FUNDED_BUYERS * 0.3 ether}(buyers, 0.3 ether);
    }

    function _logStage1(
        uint256 deployBlock,
        address deployer,
        FixtureAddrs memory fx,
        DeploymentManifest memory m,
        SafetyConstants.LaunchRecord memory rec
    ) internal pure {
        console2.log("E2E_DEPLOY_BLOCK=", deployBlock);
        console2.log("E2E_BOOTSTRAPPER=", deployer);
        console2.log("E2E_PLATFORM_TREASURY=", PLATFORM_TREASURY);
        console2.log("E2E_POOL_MANAGER=", fx.poolManager);
        console2.log("E2E_POSITION_MANAGER=", fx.positionManager);
        console2.log("E2E_V2_FACTORY=", fx.v2Factory);
        console2.log("E2E_V2_ROUTER=", fx.v2Router);
        console2.log("E2E_WETH=", fx.weth);
        console2.log("E2E_V4_SWAP_HELPER=", fx.v4Helper);
        console2.log("E2E_TOKEN_DEPLOYER=", m.tokenDeployer);
        console2.log("E2E_CURVE_DEPLOYER=", m.curveDeployer);
        console2.log("E2E_ADAPTER_DEPLOYER=", m.adapterDeployer);
        console2.log("E2E_TREASURY_DEPLOYER=", m.treasuryDeployer);
        console2.log("E2E_GOVERNANCE_DEPLOYER=", m.governanceDeployer);
        console2.log("E2E_TOKEN_FACTORY=", m.tokenFactory);
        console2.log("E2E_SIBLING_REGISTRY=", m.siblingRegistry);
        console2.log("E2E_SAFE_SUPER_HOOK=", m.safeSuperHook);
        console2.log("E2E_HOOK_SALT=", vm.toString(m.hookSalt));
        console2.log("E2E_SALT_TOKEN_DEPLOYER=", vm.toString(SALT_TOKEN_DEPLOYER));
        console2.log("E2E_SALT_CURVE_DEPLOYER=", vm.toString(SALT_CURVE_DEPLOYER));
        console2.log("E2E_SALT_ADAPTER_DEPLOYER=", vm.toString(SALT_ADAPTER_DEPLOYER));
        console2.log("E2E_SALT_TREASURY_DEPLOYER=", vm.toString(SALT_TREASURY_DEPLOYER));
        console2.log("E2E_SALT_GOVERNANCE_DEPLOYER=", vm.toString(SALT_GOVERNANCE_DEPLOYER));
        console2.log("E2E_SALT_TOKEN_FACTORY=", vm.toString(SALT_TOKEN_FACTORY));
        console2.log("E2E_TOKEN=", rec.token);
        console2.log("E2E_CURVE=", rec.curve);
        console2.log("E2E_FDC=", rec.feeDisbursement);
        console2.log("E2E_GOVERNOR=", rec.governor);
    }

    /// @notice Stage 2: Graduates the Micro curve via bounded buys respecting v1.1 opening caps
    ///         (until 25% of curve sold), the 1% whale wall, and the 3% impact cap, executes a
    ///         real post-graduation V4 swap, and triggers permissionless FDC fee collection.
    function graduateAndSwap() external {
        if (block.chainid != ChainConfigLib.ANVIL_LOCAL) revert AnvilOnly();

        SafeSuperToken token = SafeSuperToken(vm.envAddress("E2E_TOKEN"));
        BondingCurve curve = BondingCurve(payable(vm.envAddress("E2E_CURVE")));
        FeeDisbursementContract fdc = FeeDisbursementContract(payable(vm.envAddress("E2E_FDC")));
        address hookAddr = vm.envAddress("E2E_SAFE_SUPER_HOOK");
        V4SwapHelper v4Helper = V4SwapHelper(payable(vm.envAddress("E2E_V4_SWAP_HELPER")));

        uint256 maxWallet = (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS)
            / SafetyConstants.BPS_DENOMINATOR;
        uint256 buyerIdx = 0;
        bool sawOpening = false;

        while (!curve.graduated()) {
            bool inOpening = token.isOpeningPhase();
            if (inOpening) {
                sawOpening = true;
            } else if (sawOpening) {
                // Reset to buyer #0 once opening latches off so buyer #0 tops up past 0.5% for proposeCto.
                sawOpening = false;
                buyerIdx = 0;
            }

            require(buyerIdx < FUNDED_BUYERS - 5, "OUT_OF_BUYERS");
            uint256 pk = _buyerKey(buyerIdx);
            address buyer = vm.addr(pk);

            uint256 walletCap = inOpening ? (maxWallet * 44) / 100 : (maxWallet * 88) / 100;
            uint256 rotateAt = inOpening ? (maxWallet * 35) / 100 : (maxWallet * 7) / 10;

            uint256 currentBal = token.balanceOf(buyer);
            if (currentBal >= rotateAt) {
                buyerIdx++;
                continue;
            }

            uint256 vEth = curve.virtualEthReserve();
            uint256 vTok = curve.virtualTokenReserve();
            uint256 buyEth = (vEth * 120) / SafetyConstants.BPS_DENOMINATOR;
            if (inOpening) {
                uint256 openCapEth = (2_200_000e18 * vEth) / vTok;
                if (buyEth > openCapEth) buyEth = openCapEth;
            }
            if (buyEth < SafetyConstants.MIN_TRADE_ETH) buyEth = SafetyConstants.MIN_TRADE_ETH;

            uint256 estTokens = (buyEth * vTok) / (vEth + buyEth);
            if (currentBal + estTokens > walletCap) {
                uint256 allowedTok = walletCap > currentBal ? walletCap - currentBal : 0;
                buyEth = (allowedTok * vEth) / vTok;
                if (buyEth < SafetyConstants.MIN_TRADE_ETH) {
                    buyerIdx++;
                    continue;
                }
            }

            vm.startBroadcast(pk);
            curve.buy{value: buyEth}(1);
            vm.stopBroadcast();

            if (token.balanceOf(buyer) >= rotateAt) {
                buyerIdx++;
            }
        }

        // Execute a real post-graduation Uniswap V4 buy swap via V4SwapHelper.
        uint256 swapBuyerPk = _buyerKey(buyerIdx + 2);
        address swapBuyer = vm.addr(swapBuyerPk);
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(token)),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(hookAddr)
        });

        vm.startBroadcast(swapBuyerPk);
        v4Helper.buyExactEth{value: 0.05 ether}(key, 1, swapBuyer);
        vm.stopBroadcast();

        // Trigger permissionless FDC fee collection from the sealed V4 NFT position.
        vm.startBroadcast(DEPLOYER_PK);
        fdc.collect(1);
        vm.stopBroadcast();

        console2.log("E2E_GRADUATED=", curve.graduated());
        console2.log("E2E_BUYERS_USED=", buyerIdx + 1);
        console2.log("E2E_BUYER0_BALANCE=", token.balanceOf(vm.addr(_buyerKey(0))));
    }

    /// @notice Stage 3 (after +15 days warp): Submits CTO Proposal #1 from buyer #0.
    function proposeCto() external {
        if (block.chainid != ChainConfigLib.ANVIL_LOCAL) revert AnvilOnly();

        CTOGovernor governor = CTOGovernor(vm.envAddress("E2E_GOVERNOR"));
        uint256 proposerPk = _buyerKey(0);

        vm.startBroadcast(proposerPk);
        uint256 proposalId = governor.proposeSuccessor(CTO_CANDIDATE);
        vm.stopBroadcast();

        console2.log("E2E_CTO_PROPOSAL_ID=", proposalId);
    }

    function _buyerKey(uint256 index) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode("safest.e2e.anvil.buyer.v1", index)));
    }
}
