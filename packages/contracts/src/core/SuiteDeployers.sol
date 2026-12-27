// packages/contracts/src/core/SuiteDeployers.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {SafeSuperToken} from "./SafeSuperToken.sol";
import {BondingCurve} from "./BondingCurve.sol";
import {UniswapV4Adapter} from "../dex/UniswapV4Adapter.sol";
import {UniswapV2Adapter} from "../dex/UniswapV2Adapter.sol";
import {FeeDisbursementContract} from "../treasury/FeeDisbursementContract.sol";
import {AutonomousTreasury} from "../treasury/AutonomousTreasury.sol";
import {BoostVault} from "../treasury/BoostVault.sol";
import {CTOGovernor} from "../governance/CTOGovernor.sol";
import {BurnToClaimMigration} from "./BurnToClaimMigration.sol";

/// @title BaseSuiteDeployer
/// @notice Stateless, zero-argument, immutable CREATE2 deployer helper base.
///         Splits child initcodes across tiny helpers so TokenFactory and
///         every deployer stay well below the 24,576-byte EIP-170 runtime cap
///         while preserving identical deterministic CREATE2 addresses across
///         Base (8453) and Robinhood Chain (4663).
///
///         Each deployment scopes the CREATE2 salt by `msg.sender` so no third
///         party can ever squat or front-run an address predicted by TokenFactory.
abstract contract BaseSuiteDeployer {
    /// @notice Thrown when getDeployParams is called outside an active deployment.
    error NoActiveDeployment();

    // keccak256("safest.suitedeployer.factory")
    bytes32 private constant FACTORY_SLOT =
        0x9d1c2e6b0a4d7c2c1d6b8e3f4a5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f1a2b3c;

    /// @notice Forwards the active factory's staged DeployParams to the child
    ///         contract currently being constructed without redundant ABI re-encoding.
    function getDeployParams() external view returns (SafetyConstants.DeployParams memory) {
        address activeFactory;
        assembly {
            activeFactory := tload(FACTORY_SLOT)
        }
        if (activeFactory == address(0)) revert NoActiveDeployment();
        bytes4 sel = ITokenFactory.getDeployParams.selector;
        assembly {
            mstore(0x00, sel)
            let ok := staticcall(gas(), activeFactory, 0x00, 0x04, 0x00, 0x00)
            returndatacopy(0x00, 0x00, returndatasize())
            if iszero(ok) {
                revert(0x00, returndatasize())
            }
            return(0x00, returndatasize())
        }
    }

    /// @dev Sets the transient factory slot for the duration of one child deployment.
    function _setActiveFactory(address activeFactory) internal {
        assembly {
            tstore(FACTORY_SLOT, activeFactory)
        }
    }

    /// @dev Scopes a caller-supplied salt by `factory` so only `factory` can deploy
    ///      to its predicted CREATE2 addresses.
    function _scopedSalt(address factory, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(abi.encode(factory, salt));
    }
}

/// @title TokenDeployer
/// @notice Stateless CREATE2 deployer for SafeSuperToken.
contract TokenDeployer is BaseSuiteDeployer {
    function deploy(bytes32 salt) external returns (address deployed) {
        _setActiveFactory(msg.sender);
        deployed = address(new SafeSuperToken{salt: _scopedSalt(msg.sender, salt)}());
        _setActiveFactory(address(0));
    }

    function predict(address factory, bytes32 salt) external view returns (address) {
        return Create2.computeAddress(
            _scopedSalt(factory, salt), keccak256(type(SafeSuperToken).creationCode), address(this)
        );
    }
}

/// @title CurveDeployer
/// @notice Stateless CREATE2 deployer for BondingCurve.
contract CurveDeployer is BaseSuiteDeployer {
    function deploy(bytes32 salt) external returns (address deployed) {
        _setActiveFactory(msg.sender);
        deployed = address(new BondingCurve{salt: _scopedSalt(msg.sender, salt)}());
        _setActiveFactory(address(0));
    }

    function predict(address factory, bytes32 salt) external view returns (address) {
        return Create2.computeAddress(
            _scopedSalt(factory, salt), keccak256(type(BondingCurve).creationCode), address(this)
        );
    }
}

/// @title AdapterDeployer
/// @notice Stateless CREATE2 deployer for UniswapV4Adapter and UniswapV2Adapter.
contract AdapterDeployer is BaseSuiteDeployer {
    function deploy(bytes32 salt, SafetyConstants.VenueType venue)
        external
        returns (address deployed)
    {
        bytes32 scoped = _scopedSalt(msg.sender, salt);
        _setActiveFactory(msg.sender);
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            deployed = address(new UniswapV4Adapter{salt: scoped}());
        } else {
            deployed = address(new UniswapV2Adapter{salt: scoped}());
        }
        _setActiveFactory(address(0));
    }

    function predict(address factory, bytes32 salt, SafetyConstants.VenueType venue)
        external
        view
        returns (address)
    {
        bytes32 codeHash = venue == SafetyConstants.VenueType.UniswapV4
            ? keccak256(type(UniswapV4Adapter).creationCode)
            : keccak256(type(UniswapV2Adapter).creationCode);
        return Create2.computeAddress(_scopedSalt(factory, salt), codeHash, address(this));
    }
}

/// @title TreasuryDeployer
/// @notice Stateless CREATE2 deployer for FeeDisbursementContract and AutonomousTreasury.
contract TreasuryDeployer is BaseSuiteDeployer {
    function deployFdc(bytes32 salt) external returns (address deployed) {
        _setActiveFactory(msg.sender);
        deployed = address(new FeeDisbursementContract{salt: _scopedSalt(msg.sender, salt)}());
        _setActiveFactory(address(0));
    }

    function deployTreasury(bytes32 salt) external returns (address deployed) {
        _setActiveFactory(msg.sender);
        deployed = address(new AutonomousTreasury{salt: _scopedSalt(msg.sender, salt)}());
        _setActiveFactory(address(0));
    }

    function predictFdc(address factory, bytes32 salt) external view returns (address) {
        return Create2.computeAddress(
            _scopedSalt(factory, salt),
            keccak256(type(FeeDisbursementContract).creationCode),
            address(this)
        );
    }

    function predictTreasury(address factory, bytes32 salt) external view returns (address) {
        return Create2.computeAddress(
            _scopedSalt(factory, salt),
            keccak256(type(AutonomousTreasury).creationCode),
            address(this)
        );
    }
}

/// @title GovernanceDeployer
/// @notice Stateless CREATE2 deployer for BoostVault and CTOGovernor.
contract GovernanceDeployer is BaseSuiteDeployer {
    function deployBoostVault(bytes32 salt) external returns (address deployed) {
        _setActiveFactory(msg.sender);
        deployed = address(new BoostVault{salt: _scopedSalt(msg.sender, salt)}());
        _setActiveFactory(address(0));
    }

    function deployGovernor(bytes32 salt) external returns (address deployed) {
        _setActiveFactory(msg.sender);
        deployed = address(new CTOGovernor{salt: _scopedSalt(msg.sender, salt)}());
        _setActiveFactory(address(0));
    }

    function predictBoostVault(address factory, bytes32 salt) external view returns (address) {
        return Create2.computeAddress(
            _scopedSalt(factory, salt), keccak256(type(BoostVault).creationCode), address(this)
        );
    }

    function predictGovernor(address factory, bytes32 salt) external view returns (address) {
        return Create2.computeAddress(
            _scopedSalt(factory, salt), keccak256(type(CTOGovernor).creationCode), address(this)
        );
    }
}

/// @title MigrationDeployer
/// @notice Stateless CREATE2 deployer for BurnToClaimMigration. The migration
///         vault is constructed with explicit arguments (v1 token, v1.1 token,
///         cutoff timestamp, initial allocation) and no staged DeployParams, so
///         it does not use the BaseSuiteDeployer factory-staging path; it only
///         reuses the scoped-salt and prediction helpers.
contract MigrationDeployer is BaseSuiteDeployer {
    function deploy(
        bytes32 salt,
        address v1Token,
        address v11Token,
        uint256 cutoffTimestamp,
        uint256 initialAllocation
    ) external returns (address deployed) {
        deployed = address(
            new BurnToClaimMigration{salt: _scopedSalt(msg.sender, salt)}(
                v1Token, v11Token, cutoffTimestamp, initialAllocation
            )
        );
    }

    function predict(
        address factory,
        bytes32 salt,
        address v1Token,
        address v11Token,
        uint256 cutoffTimestamp,
        uint256 initialAllocation
    ) external view returns (address) {
        bytes memory initCode = abi.encodePacked(
            type(BurnToClaimMigration).creationCode,
            abi.encode(v1Token, v11Token, cutoffTimestamp, initialAllocation)
        );
        return Create2.computeAddress(_scopedSalt(factory, salt), keccak256(initCode), address(this));
    }
}
