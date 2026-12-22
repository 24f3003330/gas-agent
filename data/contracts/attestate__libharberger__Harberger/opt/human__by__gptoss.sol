// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.6;

import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";

/* Introduction of "Perwei" struct:

  To ensure accounting precising, financial and scientific applications make
  use of a so called "parts-per" notation and so it turns out that: "One part
  per hundred is generally represented by the percent sign (%)" [1].

  But with Solidity and Ethereum having a precision of up to 18 decimal points
  but no native fixed point math arithmetic functions, we have to be careful
  when e.g. calculating fractions of a value.

  E.g. in cases where we want to calculate the tax of a property that's worth
  only 1000 Wei (= 0.000000000000001 Ether) using naive percentages leads to
  inaccuracies when dealing with Solidity's division operator. Hence, libraries
  like solmate and others have come up with "parts-per"-ready implementations
  where values are scaled up. The `Perwei` struct here represents a structure
  of numerator and denominator that allows precise calculations of up to 18
  decimals in the results, e.g. Perwei(1, 1e18).

  References:
  - 1:
https://en.wikipedia.org/w/index.php?title=Parts-per_notation&oldid=1068959843

*/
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
  ) internal pure returns (uint256 nextPrice, uint256 taxes) {
    taxes = taxPerBlock(perwei, period, price);
    unchecked {
      int256 diff = int256(price) - int256(taxes);
      if (diff <= 0) {
        nextPrice = 0;
        taxes = price; // when taxes exceed price, the whole price is taken as tax
      } else {
        nextPrice = uint256(diff);
        // taxes already holds the correct tax amount
      }
    }
  }

  function taxPerBlock(
    Perwei memory perwei,
    Period memory period,
    uint256 price
  ) internal pure returns (uint256) {
    unchecked {
      uint256 diff = period.end - period.start; // period.end ≥ period.start by design
      uint256 numerator = price * diff * perwei.numerator;
      uint256 denominator = perwei.denominator * FixedPointMathLib.WAD;
      return FixedPointMathLib.fdiv(numerator, denominator, FixedPointMathLib.WAD);
    }
  }
}
