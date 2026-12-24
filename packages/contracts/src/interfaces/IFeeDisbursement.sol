// packages/contracts/src/interfaces/IFeeDisbursement.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IFeeDisbursement
/// @notice Interface for the Fee Disbursement Contract (FDC): the immutable,
///         keyless POL accounting and 6-month Creator Fee Window router
///         (Whitepaper sections 4.4 to 4.8, 5, 6). FDC has no owner, no
///         multisig, no proxy, and no pause; its only privileged caller role is
///         invoking the LP adapter's claimFees and addLiquidity.
interface IFeeDisbursement {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when LP fees are collected and split.
    /// @param ethToCreator Creator ETH credited (pull-claimable).
    /// @param ethToPol POL ETH credited.
    /// @param tokenToPol POL token credited.
    event FeesCollected(uint256 ethToCreator, uint256 ethToPol, uint256 tokenToPol);

    /// @notice Emitted when a sealed-liquidity pass executes.
    /// @param ethAdded ETH added to the sealed position.
    /// @param tokensAdded Tokens added to the sealed position.
    /// @param liquidityAdded Liquidity minted into the sealed position.
    event SealedLiquidityAdded(
        uint256 ethAdded,
        uint256 tokensAdded,
        uint128 liquidityAdded
    );

    /// @notice Emitted when T1 injects its sealed-LP share.
    /// @param ethAmount ETH deposited from the treasury.
    event PolFromTreasury(uint256 ethAmount);

    // ------------------------------------------------------------------
    // Permissionless entrypoints
    // ------------------------------------------------------------------

    /// @notice Collects LP adapter fees, swaps the Creator token fee share to
    ///         ETH (Creator is always paid in ETH, never tokens), credits
    ///         pull-claimable Creator ETH, and credits the POL buckets.
    /// @param minEthOutFromTokenFees Minimum ETH from the token fee swap (must be > 0).
    function collect(uint256 minEthOutFromTokenFees) external;

    /// @notice Executes a slippage-protected sealed-liquidity pass: verifies
    ///         spot within 5% of the hook TWAP, swaps 50% of POL ETH balanced
    ///         against POL tokens, and adds paired liquidity via the adapter.
    /// @param minTokensOut Minimum tokens required for the pass (must be > 0).
    /// @param minLiquidity Minimum liquidity that must be added (must be > 0).
    function addSealedLiquidity(uint256 minTokensOut, uint128 minLiquidity) external;

    /// @notice Accepts the T1 treasury's 50% sealed-LP injection.
    /// @dev Payable; callable by the per-token Autonomous Treasury only in
    ///      implementations (treasury-routed ETH).
    function depositPolFromTreasury() external payable;

    /// @notice Accepts a permissionless POL ETH donation into the POL ETH
    ///         bucket, matched 1:1 by POL tokens on sealed-liquidity passes.
    function depositPolEth() external payable;

    /// @notice Called once by the bonding curve at atomic graduation to anchor
    ///         the Creator Fee Window start timestamp.
    function onGraduated() external;

    // ------------------------------------------------------------------
    // Creator payouts (pull pattern)
    // ------------------------------------------------------------------

    /// @notice Withdraws credited Creator ETH (pull pattern so a reverting
    ///         payout address can never block collect).
    function withdrawCreatorEth() external;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns the pull-claimable Creator ETH balance.
    function creatorEthBalance() external view returns (uint256);

    /// @notice Returns the POL ETH bucket balance.
    function polEthBalance() external view returns (uint256);

    /// @notice Returns the POL token bucket balance.
    function polTokenBalance() external view returns (uint256);

    /// @notice Returns the graduation timestamp anchoring the Creator Fee Window.
    function graduationTimestamp() external view returns (uint256);

    /// @notice Returns the current Creator share of collected LP fees in bps
    ///         (6000, 5000, 4000, 3000, 2000, 1000 bps across months 1-6,
    ///         then 0 forever).
    function currentCreatorFeeWindowBps() external view returns (uint256);
}