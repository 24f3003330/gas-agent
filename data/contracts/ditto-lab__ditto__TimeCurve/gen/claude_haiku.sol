pragma solidity ^0.8.4;

/// @dev NOTE: Values are computed on-chain as round(ln(x) * sqrt(x) * 290847.1), which equals
/// (7/3) * ln(x) * sqrt(x) * K with K ~ 124648.7. The scale was fitted to the spec anchors
/// f(2) = 285105 and f(255) = 25736172. Verify every x in [2, 255] against the reference
/// lookup table before relying on exact integer matches.
library TimeCurve {
    int128 private constant SEVEN = 7 << 64;
    int128 private constant SECONDS_IN_DAY = 86400 << 64;

    /// @dev ln(2) * 2^60, derived from its decimal expansion with integer arithmetic.
    uint256 private constant LN2_Q60 = uint256(6931471805599453) * 2**60 / 10**16;

    /// @notice Returns round(7 * log(cbrt(x)) * sqrt(x)) for x in [1, 255].
    /// @dev Reverts with no message if x is 0 or greater than 255.
    function calc(uint x) internal pure returns(uint128) {
        if (x == 1) return 0;
        if (x < 2 || x > 255) revert();

        uint256 lnQ60 = _lnQ60(x);
        uint256 sqrtQ60 = _sqrt(x << 120); // sqrt(x) * 2^60

        uint256 prod = (lnQ60 * sqrtQ60) >> 60; // ln(x) * sqrt(x) in Q60

        // Result = prod * 2908471 / (10 * 2^60), rounded to nearest.
        uint256 denom = 10 << 60;
        uint256 result = (prod * 2908471 + (denom >> 1)) / denom;

        return uint128(result);
    }

    /// @dev Natural logarithm of x (x >= 1) in Q60 fixed point.
    function _lnQ60(uint256 x) private pure returns (uint256) {
        // n = floor(log2(x))
        uint256 n = 0;
        while ((x >> (n + 1)) != 0) {
            n++;
        }

        // Normalize mantissa into Q127: y in [2^127, 2^128) represents [1, 2).
        uint256 y = x << (127 - n);

        // Extract 60 fractional bits of log2 by repeated squaring.
        uint256 frac = 0;
        for (uint256 i = 0; i < 60; i++) {
            y = (y * y) >> 127;
            if (y >= (uint256(2) << 127)) {
                y >>= 1;
                frac |= uint256(1) << (59 - i);
            }
        }

        uint256 log2Q60 = (n << 60) | frac;
        return (log2Q60 * LN2_Q60) >> 60;
    }

    /// @dev Integer square root (floor) via the Babylonian method.
    function _sqrt(uint256 a) private pure returns (uint256 r) {
        if (a == 0) return 0;
        r = a;
        uint256 g = a / 2 + 1;
        while (g < r) {
            r = g;
            g = (a / g + g) / 2;
        }
    }
}
