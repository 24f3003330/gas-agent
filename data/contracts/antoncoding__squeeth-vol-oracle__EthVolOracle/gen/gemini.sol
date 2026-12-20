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
        squeethController = controller;
        squeethPool = controller.wPowerPerpPool();
        wethPool = controller.ethQuoteCurrencyPool();
        weth = controller.weth();
        squeeth = controller.wPowerPerp();
        usdc = controller.quoteCurrency();
    }

    function getEthTwaIV(uint32 secondsAgo) external view returns (uint256 impliedVol) {
        uint256 squeethEth = _fetchSqueethTwap(secondsAgo);
        uint256 ethUsd = _fetchEthTwap(secondsAgo);

        if (ethUsd >= squeethEth) {
            return 0;
        }

        uint256 ratio = squeethEth.divWadDown(ethUsd);
        uint256 logRatio = uint256(FixedPointMathLib.ln(int256(ratio)));
        uint256 multiplier = (365 * 1e19) / 175;
        impliedVol = (logRatio * multiplier).sqrt();
    }

    function getImpliedFunding(uint32 secondsAgo) public view returns (uint256 impliedFunding) {
        uint256 squeethEth = _fetchSqueethTwap(secondsAgo);
        uint256 ethUsd = _fetchEthTwap(secondsAgo);

        if (ethUsd >= squeethEth || ethUsd == 0) {
            return 0;
        }

        uint256 ratio = squeethEth.divWadDown(ethUsd);
        uint256 logRatio = uint256(FixedPointMathLib.ln(int256(ratio)));
        impliedFunding = (logRatio * 10) / 175;
    }

    function fetchSqueethTwap(uint32 secondsAgo) external view returns (uint256) {
        return _fetchSqueethTwap(secondsAgo);
    }

    function fetchEthTwap(uint32 secondsAgo) external view returns (uint256) {
        return _fetchEthTwap(secondsAgo);
    }

    function _fetchSqueethTwap(uint32 secondsAgo) internal view returns (uint256) {
        (int24 arithmeticMeanTick, ) = OracleLibrary.consult(squeethPool, secondsAgo);
        uint256 rawQuote = OracleLibrary.getQuoteAtTick(
            arithmeticMeanTick,
            1e22,
            squeeth,
            weth
        );
        uint256 normFactor = squeethController.normalizationFactor();
        return rawQuote.divWadDown(normFactor);
    }

    function _fetchEthTwap(uint32 secondsAgo) internal view returns (uint256) {
        (int24 arithmeticMeanTick, ) = OracleLibrary.consult(wethPool, secondsAgo);
        return OracleLibrary.getQuoteAtTick(
            arithmeticMeanTick,
            1e30,
            weth,
            usdc
        );
    }
}
