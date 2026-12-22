pragma solidity ^0.8.6;

import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";

struct Perwei {
    uint256 numerator;
    uint256 denominator;
    address beneficiary;
}

struct Period {
    uint256 start;
    uint256 end;
}

library Harberger {
    /// @notice Calculates the next price and taxes for a given period.
    /// @param perwei The tax rate and beneficiary.
    /// @param period The time interval.
    /// @param prevPrice The price at the start of the period.
    /// @return nextPrice The price for the next period.
    /// @return taxes The tax amount for this period.
    function pay(
        Perwei memory perwei,
        Period memory period,
        uint256 prevPrice
    ) internal pure returns (uint256 nextPrice, uint256 taxes) {
        (nextPrice, taxes) = getNextPrice(perwei, period, prevPrice);
        if (taxes > prevPrice) {
            revert("taxes too high");
        }
    }

    /// @notice Determines the next price after taxes are applied.
    /// @param perwei The tax rate and beneficiary.
    /// @param period The time interval.
    /// @param price The current price.
    /// @return nextPrice The price after tax (or 0 if tax >= price).
    /// @return taxes The tax amount (capped at price when tax >= price).
    function getNextPrice(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256 nextPrice, uint256 taxes) {
        taxes = taxPerBlock(perwei, period, price);
        int256 diff = int256(price) - int256(taxes);
        if (diff <= 0) {
            // Tax is equal to or exceeds the price; cap tax at price.
            return (0, price);
        } else {
            return (uint256(diff), taxes);
        }
    }

    /// @notice Calculates the tax owed for a period based on a perwei rate.
    /// @param perwei The tax rate and beneficiary.
    /// @param period The time interval.
    /// @param price The current price.
    /// @return tax The tax amount for the period.
    function taxPerBlock(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256 tax) {
        // This will automatically revert if period.end < period.start (underflow).
        uint256 diff = period.end - period.start;

        // If any component is zero, the result is zero.
        if (price == 0 || diff == 0 || perwei.numerator == 0) {
            return 0;
        }

        // Compute numerator: price * diff * perwei.numerator
        uint256 numerator = price * diff * perwei.numerator;

        // Compute denominator: perwei.denominator * WAD
        // This will revert if perwei.denominator == 0 due to division by zero in fdiv.
        uint256 denominator = perwei.denominator * FixedPointMathLib.WAD;

        tax = FixedPointMathLib.fdiv(numerator, denominator);
    }
}
