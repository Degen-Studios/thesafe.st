// packages/contracts/src/libraries/CurveMathLib.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {SafetyConstants} from "./SafetyConstants.sol";

/// @title CurveMathLib
/// @notice Pure fixed-point constant-product virtual AMM math for the SafeSuperToken
///         bonding curve (Whitepaper sections 1.4, 2.6, 10).
///
///         Supply split for every preset:
///         - ySale = 50% of TOTAL_SUPPLY sold on the curve.
///         - yLp   = 25% of TOTAL_SUPPLY migrated to sealed LP at graduation.
///         - yBurn = 25% of TOTAL_SUPPLY atomically burned at graduation.
///         - yPad  = 25% of TOTAL_SUPPLY virtual token pad (equal to yLp).
///
///         With preset virtual ETH reserve V and graduation target R = V,
///         the invariant is k = V * Y0 where Y0 = ySale + yLp + yPad = S. When
///         all ySale tokens are sold the reserve is Y1 = yLp + yPad = S / 2, so
///         X1 = k / Y1 = 2 * V and the curve raises exactly R = X1 - V = V.
///         Curve exit spot price P1 = (2 * V) / (S / 2) equals the DEX seeding
///         price R / yLp = V / (S / 4) = 4 * V / S, producing exact zero price
///         discontinuity at graduation on both the V4 and V2 venues.
///
///         All division rounding is floored, which always rounds in the
///         protocol's favor (fewer tokens out on buys, less ETH out on sells).
library CurveMathLib {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a quote would move spot price by more than 300 bps.
    error PriceImpactTooHigh(uint256 impactBps, uint256 maxImpactBps);
    /// @notice Thrown when reserves or inputs are zero or out of range.
    error InvalidCurveInput();

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice Static parameters of a bonding curve preset.
    struct PresetParams {
        // Virtual ETH reserve V at curve start.
        uint256 virtualEth;
        // Graduation ETH target R = V (exact zero price discontinuity).
        uint256 graduationEthTarget;
        // Tokens sold on the curve (50% of supply).
        uint256 curveSaleTokens;
        // Tokens migrated to sealed LP at graduation (25% of supply).
        uint256 lpMigrationTokens;
        // Tokens atomically burned at graduation (25% of supply).
        uint256 graduationBurnTokens;
        // Virtual token pad (25% of supply, equal to yLp).
        uint256 virtualTokenPad;
    }

    /// @notice Result of a curve quote including the exact spot price impact.
    struct Quote {
        // Tokens or ETH exchanged, rounded in the protocol's favor.
        uint256 amountOut;
        // Spot price impact of the trade in bps.
        uint256 impactBps;
    }

    // ------------------------------------------------------------------
    // Presets
    // ------------------------------------------------------------------

    /// @notice Returns the frozen parameters for a curve preset.
    /// @param preset The curve preset.
    /// @return params The preset parameters.
    function getPresetParams(SafetyConstants.CurvePreset preset)
        internal
        pure
        returns (PresetParams memory params)
    {
        uint256 virtualEth;
        if (preset == SafetyConstants.CurvePreset.Micro) {
            virtualEth = 6 ether;
        } else if (preset == SafetyConstants.CurvePreset.Standard) {
            virtualEth = 12 ether;
        } else if (preset == SafetyConstants.CurvePreset.Deep) {
            virtualEth = 24 ether;
        } else {
            revert InvalidCurveInput();
        }

        // R = V gives exact zero price discontinuity on both V4 and V2:
        // P1 = (2 * V) / (S / 2) == R / yLp = V / (S / 4) == 4 * V / S.
        uint256 curveSaleTokens = SafetyConstants.TOTAL_SUPPLY / 2;
        uint256 lpMigrationTokens = SafetyConstants.TOTAL_SUPPLY / 4;
        uint256 graduationBurnTokens =
            SafetyConstants.TOTAL_SUPPLY - curveSaleTokens - lpMigrationTokens;
        uint256 virtualTokenPad = lpMigrationTokens;

        params = PresetParams({
            virtualEth: virtualEth,
            graduationEthTarget: virtualEth,
            curveSaleTokens: curveSaleTokens,
            lpMigrationTokens: lpMigrationTokens,
            graduationBurnTokens: graduationBurnTokens,
            virtualTokenPad: virtualTokenPad
        });
    }

    /// @notice Returns the initial virtual token reserve
    ///         Y0 = ySale + yLp + yPad (= TOTAL_SUPPLY for every preset).
    function initialVirtualTokens() internal pure returns (uint256) {
        uint256 curveSaleTokens = SafetyConstants.TOTAL_SUPPLY / 2;
        uint256 lpMigrationTokens = SafetyConstants.TOTAL_SUPPLY / 4;
        return curveSaleTokens + lpMigrationTokens + lpMigrationTokens;
    }

    /// @notice Returns the constant product invariant k = V * Y0 for a preset.
    function invariantK(uint256 virtualEth) internal pure returns (uint256) {
        if (virtualEth == 0) revert InvalidCurveInput();
        return virtualEth * initialVirtualTokens();
    }

    // ------------------------------------------------------------------
    // Quotes
    // ------------------------------------------------------------------

    /// @notice Quotes tokens out for a net ETH buy against virtual reserves.
    ///         Rounding floors tokensOut in the protocol's favor and the exact
    ///         spot impact must stay within MAX_PRICE_IMPACT_BPS.
    /// @param virtualEth Current virtual ETH reserve X.
    /// @param virtualTokens Current virtual token reserve Y.
    /// @param netEthIn Net ETH input after fees (must be > 0).
    /// @return quote tokensOut and exact impact in bps.
    function quoteBuy(
        uint256 virtualEth,
        uint256 virtualTokens,
        uint256 netEthIn
    ) internal pure returns (Quote memory quote) {
        if (virtualEth == 0 || virtualTokens == 0 || netEthIn == 0) revert InvalidCurveInput();

        // Invariant from the CURRENT reserves; invariantK(virtualEth) is only
        // valid at curve start and would misprice every mid-curve trade.
        uint256 k = virtualEth * virtualTokens;
        uint256 ethOut = virtualEth + netEthIn;

        // tokensOut = Y - ceil(k / (X + dX)), truly floored in the protocol's favor
        // so the post-trade constant-product invariant never shrinks even by 1 wei.
        uint256 newReserve = Math.ceilDiv(k, ethOut);
        if (newReserve >= virtualTokens) revert InvalidCurveInput();
        uint256 tokensOut = virtualTokens - newReserve;

        // Exact impact: (X'Y - XY') * BPS / (X * Y') with Y' = k / X'.
        quote.amountOut = tokensOut;
        quote.impactBps = _buyImpactBps(virtualEth, virtualTokens, ethOut, newReserve);
        _requireImpact(quote.impactBps);
    }

    /// @notice Quotes gross ETH out for a token sell into virtual reserves.
    ///         Rounding floors grossEthOut in the protocol's favor and the exact
    ///         spot impact must stay within MAX_PRICE_IMPACT_BPS.
    /// @param virtualEth Current virtual ETH reserve X.
    /// @param virtualTokens Current virtual token reserve Y.
    /// @param tokensIn Tokens sold into the curve (must be > 0).
    /// @return quote grossEthOut and exact impact in bps.
    function quoteSell(
        uint256 virtualEth,
        uint256 virtualTokens,
        uint256 tokensIn
    ) internal pure returns (Quote memory quote) {
        if (virtualEth == 0 || virtualTokens == 0 || tokensIn == 0) revert InvalidCurveInput();

        // Invariant from the CURRENT reserves; invariantK(virtualEth) is only
        // valid at curve start and would misprice every mid-curve trade.
        uint256 k = virtualEth * virtualTokens;
        uint256 newReserve = virtualTokens + tokensIn;

        // grossEthOut = X - ceil(k / (Y + dY)), truly floored in the protocol's favor
        // so the post-trade constant-product invariant never shrinks even by 1 wei.
        uint256 ethReserve = Math.ceilDiv(k, newReserve);
        if (ethReserve >= virtualEth) revert InvalidCurveInput();
        uint256 grossEthOut = virtualEth - ethReserve;

        quote.amountOut = grossEthOut;
        quote.impactBps = _sellImpactBps(virtualEth, virtualTokens, ethReserve, newReserve);
        _requireImpact(quote.impactBps);
    }

    /// @notice Checks a buy's spot price impact without executing it.
    /// @param virtualEth Current virtual ETH reserve.
    /// @param virtualTokens Current virtual token reserve.
    /// @param netEthIn Net ETH input.
    /// @return impactBps Exact impact in bps.
    function checkBuyImpact(
        uint256 virtualEth,
        uint256 virtualTokens,
        uint256 netEthIn
    ) internal pure returns (uint256 impactBps) {
        if (virtualEth == 0 || virtualTokens == 0 || netEthIn == 0) revert InvalidCurveInput();
        // Invariant from the CURRENT reserves; invariantK(virtualEth) is only
        // valid at curve start and would misprice every mid-curve trade.
        uint256 ethOut = virtualEth + netEthIn;
        uint256 newReserve = Math.ceilDiv(virtualEth * virtualTokens, ethOut);
        if (newReserve >= virtualTokens) revert InvalidCurveInput();
        impactBps = _buyImpactBps(virtualEth, virtualTokens, ethOut, newReserve);
        _requireImpact(impactBps);
    }

    /// @notice Checks a sell's spot price impact without executing it.
    /// @param virtualEth Current virtual ETH reserve.
    /// @param virtualTokens Current virtual token reserve.
    /// @param tokensIn Tokens sold into the curve.
    /// @return impactBps Exact impact in bps.
    function checkSellImpact(
        uint256 virtualEth,
        uint256 virtualTokens,
        uint256 tokensIn
    ) internal pure returns (uint256 impactBps) {
        if (virtualEth == 0 || virtualTokens == 0 || tokensIn == 0) revert InvalidCurveInput();
        // Invariant from the CURRENT reserves; invariantK(virtualEth) is only
        // valid at curve start and would misprice every mid-curve trade.
        uint256 newReserve = virtualTokens + tokensIn;
        uint256 ethReserve = Math.ceilDiv(virtualEth * virtualTokens, newReserve);
        if (ethReserve >= virtualEth) revert InvalidCurveInput();
        impactBps = _sellImpactBps(virtualEth, virtualTokens, ethReserve, newReserve);
        _requireImpact(impactBps);
    }

    // ------------------------------------------------------------------
    // Graduation price
    // ------------------------------------------------------------------

    /// @notice Computes the exact Uniswap V4 sqrtPriceX96 for seeding the DEX at
    ///         graduation, matching P = R_target / yLp with exact zero
    ///         discontinuity versus the curve exit price 4 * V / S.
    ///
    ///         Uniswap V4 price is token1 per token0 in raw units. With native ETH
    ///         as currency0 and the SafeSuperToken as currency1:
    ///         sqrtPriceX96 = sqrt(tokenReserve * 2^192 / ethReserve).
    /// @param ethReserve ETH reserve paired with the token reserve (R_target).
    /// @param tokenReserve Token reserve paired with the ETH reserve (yLp).
    /// @return sqrtPriceX96 The exact Q64.96 sqrt price for pool initialization.
    function computeGraduationSqrtPriceX96(uint256 ethReserve, uint256 tokenReserve)
        internal
        pure
        returns (uint160 sqrtPriceX96)
    {
        if (ethReserve == 0 || tokenReserve == 0) revert InvalidCurveInput();
        // Scale token reserve up by 2^192 before dividing so the integer sqrt
        // lands directly in Q64.96 without precision loss beyond one ulp.
        // mulDiv avoids the intermediate overflow of (tokenReserve << 192).
        uint256 scaled = Math.mulDiv(tokenReserve, uint256(1) << 192, ethReserve);
        uint256 root = Math.sqrt(scaled);
        sqrtPriceX96 = _toU160(root);
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    /// @dev Exact buy impact: (X'Y - XY') * BPS / (X * Y'), integer only.
    ///      Buys raise spot price, so the numerator uses post-trade reserves.
    function _buyImpactBps(
        uint256 x,
        uint256 y,
        uint256 xPrime,
        uint256 yPrime
    ) private pure returns (uint256) {
        // X'Y - XY' is strictly positive for buys (price rises).
        uint256 numerator = xPrime * y - x * yPrime;
        if (numerator == 0) return 0;
        return Math.mulDiv(numerator, SafetyConstants.BPS_DENOMINATOR, x * yPrime);
    }

    /// @dev Exact sell impact: (XY' - X'Y) * BPS / (X * Y'), integer only.
    ///      Sells lower spot price, so the numerator uses the pre-trade ordering.
    function _sellImpactBps(
        uint256 x,
        uint256 y,
        uint256 xPrime,
        uint256 yPrime
    ) private pure returns (uint256) {
        // XY' - X'Y is strictly positive for sells (price falls).
        uint256 numerator = x * yPrime - xPrime * y;
        if (numerator == 0) return 0;
        return Math.mulDiv(numerator, SafetyConstants.BPS_DENOMINATOR, x * yPrime);
    }

    /// @dev Reverts unless impact is within the frozen 300 bps cap.
    function _requireImpact(uint256 impactBps) private pure {
        if (impactBps > SafetyConstants.MAX_PRICE_IMPACT_BPS) {
            revert PriceImpactTooHigh(impactBps, SafetyConstants.MAX_PRICE_IMPACT_BPS);
        }
    }

    /// @dev Narrows a sqrt price into the 160-bit Q64.96 field, reverting
    ///      InvalidCurveInput instead of silently truncating.
    function _toU160(uint256 value) private pure returns (uint160) {
        if (value > type(uint160).max) revert InvalidCurveInput();
        // casting to 'uint160' is safe because value is bounded by the check
        // above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint160(value);
    }
}