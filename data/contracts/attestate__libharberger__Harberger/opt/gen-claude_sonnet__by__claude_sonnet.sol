// SPDX-License-Identifier: MIT
pragma solidity ^0.8.6;

import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";

/// @notice Fractional tax rate and the address that receives the taxes.
struct Perwei {
  uint256 numerator;
  uint256 denominator;
  address beneficiary;
}

/// @notice Time interval over which tax accrues.
struct Period {
  uint256 start;
  uint256 end;
}

/// @title Harberger
/// @notice Pure math for a Harberger tax, where an asset's price decays by the tax owed each period.
library Harberger {
    /// @notice Computes the price for the next period and the taxes owed for this one.
    /// @param perwei Tax rate and beneficiary.
    /// @param period Interval being taxed.
    /// @param prevPrice Price at the start of the period.
    /// @return nextPrice Price after subtracting taxes.
    /// @return taxes Taxes owed, never more than `prevPrice`.
    function pay(
        Perwei memory perwei,
        Period memory period,
        uint256 prevPrice
    ) internal pure returns (uint256 nextPrice, uint256 taxes) {
        // getNextPrice caps taxes at prevPrice, so no further bound check is needed.
        return getNextPrice(perwei, period, prevPrice);
    }

    /// @notice Computes the next price and taxes, capping the taxes at `price`.
    /// @param perwei Tax rate and beneficiary.
    /// @param period Interval being taxed.
    /// @param price Current price.
    /// @return The next price, or zero if the taxes consume the whole price.
    /// @return The taxes owed.
    function getNextPrice(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256, uint256) {
        uint256 taxes = taxPerBlock(perwei, period, price);

        // Compare unsigned values to avoid unchecked casts to int256.
        if (taxes >= price) {
            return (0, price);
        }

        // Cannot underflow: taxes < price here.
        unchecked {
            return (price - taxes, taxes);
        }
    }

    /// @notice Computes the uncapped taxes accrued on `price` over `period`.
    /// @dev Reverts if `period.end < period.start`, `perwei.denominator` is zero,
    /// or an intermediate product overflows.
    /// @param perwei Tax rate and beneficiary.
    /// @param period Interval being taxed.
    /// @param price Current price.
    /// @return The taxes, rounded down.
    function taxPerBlock(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256) {
        // Computed first so that an invalid period reverts before anything else.
        uint256 diff = period.end - period.start;

        return
            FixedPointMathLib.fdiv(
                price * diff * perwei.numerator,
                perwei.denominator * FixedPointMathLib.WAD,
                FixedPointMathLib.WAD
            );
    }
}
