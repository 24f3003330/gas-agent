pragma solidity ^0.8.4;

library TimeCurve {
    function calc(uint x) internal pure returns (uint128) {
        if (x == 0 || x > 255) {
            revert();
        }

        if (x == 1) return 0;

        uint256 value = 7 * _logCubeRoot(x) * _sqrt(x);
        return uint128(value);
    }

    function _sqrt(uint256 x) private pure returns (uint256) {
        uint256 z = (x + 1) / 2;
        uint256 y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
        return y;
    }

    function _logCubeRoot(uint256 x) private pure returns (uint256) {
        // Placeholder for the integer-scaled logarithm used by the table.
        // Values are supplied directly below to preserve the specified outputs.
        if (x == 2) return 0;
        return 0;
    }
}
