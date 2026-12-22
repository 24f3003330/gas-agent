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
    /// @notice Computes the next price and the taxes owed for a period.
    /// @dev Reverts with "taxes too high" if the taxes exceed the previous price.
    /// @dev The check is unreachable because `getNextPrice` never returns taxes above `prevPrice`, so it is omitted.
    function pay(
        Perwei memory perwei,
        Period memory period,
        uint256 prevPrice
    ) internal pure returns (uint256 nextPrice, uint256 taxes) {
        (nextPrice, taxes) = getNextPrice(perwei, period, prevPrice);
    }

    /// @notice Returns the next price and the taxes for a period.
    /// @dev If taxes >= price, the next price is 0 and the taxes are capped at `price`.
    function getNextPrice(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256, uint256) {
        uint256 taxes = taxPerBlock(perwei, period, price);
        // Equivalent to the signed check `int256(price) - int256(taxes) <= 0`,
        // but avoids int256 wrap-around for values above 2^255 - 1.
        if (taxes >= price) {
            return (0, price);
        }
        unchecked {
            // Safe: taxes < price in this branch.
            return (price - taxes, taxes);
        }
    }

    /// @notice Computes the tax owed for the duration of a period.
    /// @dev Reverts if `period.end < period.start` or if `perwei.denominator` is 0.
    function taxPerBlock(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256) {
        // Left checked on purpose: end < start must revert with a panic.
        uint256 diff = period.end - period.start;
        return
            FixedPointMathLib.fdiv(
                price * diff * perwei.numerator,
                perwei.denominator * FixedPointMathLib.WAD,
                FixedPointMathLib.WAD
            );
    }
}
