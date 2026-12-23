pragma solidity ^0.8.4;

library TimeCurve {
    int128 private constant SEVEN = 7 << 64;
    int128 private constant SECONDS_IN_DAY = 86400 << 64;

    /// @dev Returns floor(86400 * 7 * log2(x) / 3 * sqrt(x)) for x in [1, 255], i.e. 7*log(cbrt(x))*sqrt(x)
    ///      scaled by SECONDS_IN_DAY. Reverts with no message otherwise.
    function calc(uint x) internal pure returns(uint128) {
        if (x < 1 || x > 255) {
            revert();
        }
        if (x == 1) {
            return 0;
        }

        // integer part of log2(x)
        uint n = 0;
        for (uint t = x; t > 1; t >>= 1) {
            n++;
        }

        // fractional part of log2(x) in Q64, using a Q120 mantissa in [1, 2)
        uint r = x << (120 - n);
        uint frac = 0;
        for (uint i = 1; i <= 64; i++) {
            r = (r * r) >> 120;
            if (r >= (uint(1) << 121)) {
                frac |= uint(1) << (64 - i);
                r >>= 1;
            }
        }
        uint log2Q64 = (n << 64) | frac;

        // sqrt(x) in Q64
        uint a = x << 128;
        uint z = a;
        uint y = (a >> 1) + 1;
        while (y < z) {
            z = y;
            y = (a / y + y) >> 1;
        }
        uint sqrtQ64 = z;

        // 86400 * 7 / 3 = 201600
        uint result = (log2Q64 * sqrtQ64 * 201600) >> 128;
        return uint128(result);
    }
}
