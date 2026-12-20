pragma solidity ^0.7.6;

import {ISqueethController} from "./interfaces/ISqueethController.sol";
import {IUniswapV3Pool} from "./interfaces/IUniswapV3Pool.sol";
import {IERC20} from "./interfaces/IERC20.sol";
import {OracleLibrary} from "./libraries/OracleLibrary.sol";
import {FixedPointMathLib} from "./libraries/FixedPointMathLib.sol";

contract EthVolOracle {
    using FixedPointMathLib for uint256;

    ISqueethController public immutable squeethController;
    address public immutable squeethPool;
    address public immutable wethPool;
    address public immutable weth;
    address public immutable squeeth;
    address public immutable usdc;

    constructor(address _squeethController) {
        ISqueethController controller = ISqueethController(_squeethController);

        squeethPool = controller.wPowerPerpPool();
        wethPool = controller.ethQuoteCurrencyPool();
        weth = controller.weth();
        squeeth = controller.wPowerPerp();
        usdc = controller.quoteCurrency();
        squeethController = controller;
    }

    /**
     * @notice Time-weighted average implied volatility of ETH, scaled by 1e18.
     * @param secondsAgo seconds in the past to start the TWAP window
     */
    function getEthTwaIV(uint32 secondsAgo) external view returns (uint256 impliedVol) {
        uint256 squeethEth = _fetchSqueethTwap(secondsAgo);
        uint256 ethUsd = _fetchEthTwap(secondsAgo);

        if (ethUsd > squeethEth) return 0;

        uint256 ratio = squeethEth.divWadDown(ethUsd);

        // 365 / 17.5 scaled by 1e19 (1e18 from ln precision, 1e1 from 175 / 10)
        uint256 multiplier = (365 * 1e19) / 175;

        uint256 logRatio = uint256(FixedPointMathLib.ln(int256(ratio)));

        impliedVol = FixedPointMathLib.sqrt(logRatio * multiplier);
    }

    /**
     * @notice Time-weighted average implied funding rate, scaled by 1e18.
     * @param secondsAgo seconds in the past to start the TWAP window
     */
    function getImpliedFunding(uint32 secondsAgo) public view returns (uint256 impliedFunding) {
        uint256 squeethEth = _fetchSqueethTwap(secondsAgo);
        uint256 ethUsd = _fetchEthTwap(secondsAgo);

        if (ethUsd > squeethEth || ethUsd == 0) return 0;

        uint256 ratio = squeethEth.divWadDown(ethUsd);

        uint256 logRatio = uint256(FixedPointMathLib.ln(int256(ratio)));

        impliedFunding = (logRatio * 10) / 175;
    }

    /**
     * @notice TWAP of Squeeth priced in WETH, scaled by 1e18.
     */
    function fetchSqueethTwap(uint32 secondsAgo) external view returns (uint256) {
        return _fetchSqueethTwap(secondsAgo);
    }

    /**
     * @notice TWAP of WETH priced in USDC, scaled by 1e18.
     */
    function fetchEthTwap(uint32 secondsAgo) external view returns (uint256) {
        return _fetchEthTwap(secondsAgo);
    }

    function _fetchSqueethTwap(uint32 secondsAgo) internal view returns (uint256) {
        int24 meanTick = OracleLibrary.consultArithmeticMeanTick(squeethPool, secondsAgo);

        // 1e18 (1 WETH) * 1e4 (Squeeth scaling factor)
        uint256 rawPrice = OracleLibrary.getQuoteAtTick(meanTick, uint128(1e22), squeeth, weth);

        return rawPrice.divWadDown(squeethController.normalizationFactor());
    }

    function _fetchEthTwap(uint32 secondsAgo) internal view returns (uint256) {
        int24 meanTick = OracleLibrary.consultArithmeticMeanTick(wethPool, secondsAgo);

        // 1e18 (1 WETH) * 1e12 (decimal difference between WETH and USDC)
        return OracleLibrary.getQuoteAtTick(meanTick, uint128(1e30), weth, usdc);
    }
}
