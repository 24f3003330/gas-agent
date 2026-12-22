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
    using FixedPointMathLib for uint256;

    function pay(Perwei memory perwei, Period memory period, uint256 prevPrice) internal pure returns (uint256 nextPrice, uint256 taxes) {
        (nextPrice, taxes) = getNextPrice(perwei, period, prevPrice);
        require(taxes <= prevPrice, "taxes too high");
        return (nextPrice, taxes);
    }

    function getNextPrice(Perwei memory perwei, Period memory period, uint256 price) internal pure returns (uint256, uint256) {
        uint256 taxes = taxPerBlock(perwei, period, price);
        int256 diff = int256(price) - int256(taxes);

        if (diff <= 0) {
            return (0, price);
        } else {
            return (uint256(diff), taxes);
        }
    }

    function taxPerBlock(Perwei memory perwei, Period memory period, uint256 price) internal pure returns (uint256) {
        uint256 duration = period.end - period.start;
        if (duration == 0 || price == 0 || perwei.numerator == 0) {
            return 0;
        }

        uint256 numerator = price * duration * perwei.numerator;
        uint256 denominator = perwei.denominator * FixedPointMathLib.WAD;

        return numerator.fdiv(denominator);
    }
}
