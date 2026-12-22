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
    function pay(
        Perwei memory perwei,
        Period memory period,
        uint256 prevPrice
    ) internal pure returns (uint256 nextPrice, uint256 taxes) {
        (nextPrice, taxes) = getNextPrice(perwei, period, prevPrice);
        require(taxes <= prevPrice, "taxes too high");
    }

    function getNextPrice(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256, uint256) {
        uint256 taxes = taxPerBlock(perwei, period, price);
        if (taxes >= price) {
            return (0, price);
        }
        return (price - taxes, taxes);
    }

    function taxPerBlock(
        Perwei memory perwei,
        Period memory period,
        uint256 price
    ) internal pure returns (uint256) {
        uint256 diff = period.end - period.start;
        return FixedPointMathLib.fdiv(
            price * diff * perwei.numerator,
            perwei.denominator * FixedPointMathLib.WAD
        );
    }
}
