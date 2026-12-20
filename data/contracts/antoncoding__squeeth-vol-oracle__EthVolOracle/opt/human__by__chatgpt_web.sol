// SPDX-License-Identifier: MIT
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

    uint256 private constant multiplier =
        uint256((uint256(365) * 1e19) / 175);

    constructor(address _squeethController) {
        ISqueethController controller =
            ISqueethController(_squeethController);

        squeethPool = controller.wPowerPerpPool();
        wethPool = controller.ethQuoteCurrencyPool();

        weth = controller.weth();
        squeeth = controller.wPowerPerp();
        usdc = controller.quoteCurrency();

        squeethController = controller;
    }

    function getEthTwaIV(uint32 secondsAgo)
        external
        view
        returns (uint256 impliedVol)
    {
        impliedVol = _getImpliedValue(secondsAgo, false);
    }

    function getImpliedFunding(uint32 secondsAgo)
        public
        view
        returns (uint256 impliedFunding)
    {
        impliedFunding = _getImpliedValue(secondsAgo, true);
    }

    function _getImpliedValue(uint32 secondsAgo, bool funding)
        private
        view
        returns (uint256)
    {
        uint256 squeethEth = _fetchSqueethTwap(secondsAgo);
        uint256 ethUsd = _fetchEthTwap(secondsAgo);

        if (ethUsd > squeethEth) return 0;

        // Preserve the different zero-price behavior of the two
        // public functions.
        if (funding && ethUsd == 0) return 0;

        uint256 logRatio = squeethEth.divWadDown(ethUsd).ln();

        if (funding) {
            return (logRatio * 10) / 175;
        }

        return (logRatio * multiplier).sqrt();
    }

    function fetchSqueethTwap(uint32 secondsAgo)
        external
        view
        returns (uint256)
    {
        return _fetchSqueethTwap(secondsAgo);
    }

    function fetchEthTwap(uint32 secondsAgo)
        external
        view
        returns (uint256)
    {
        return _fetchEthTwap(secondsAgo);
    }

    function _fetchSqueethTwap(uint32 secondsAgo)
        internal
        view
        returns (uint256)
    {
        uint256 wsqueethPrice = _fetchRawTwap(
            squeethPool,
            squeeth,
            weth,
            1e22,
            secondsAgo
        );

        return wsqueethPrice.divWadDown(
            squeethController.normalizationFactor()
        );
    }

    function _fetchEthTwap(uint32 secondsAgo)
        internal
        view
        returns (uint256 price)
    {
        return _fetchRawTwap(
            wethPool,
            weth,
            usdc,
            1e30,
            secondsAgo
        );
    }

    function _fetchRawTwap(
        address pool,
        address base,
        address quote,
        uint128 amountIn,
        uint32 secondsAgo
    ) internal view returns (uint256) {
        return OracleLibrary.getQuoteAtTick(
            OracleLibrary.consultArithmeticMeanTick(pool, secondsAgo),
            amountIn,
            base,
            quote
        );
    }

    // Optimization notes:
    // Shared implied-value computation reduces duplicated logic.
    // Redundant intermediate assignments have been removed.
    // Arithmetic order, overflow semantics, external call order,
    // and distinct zero-price handling are preserved.
    // No inline assembly or additional storage is introduced.
    // Compilation, regression tests, and gas benchmarks have not
    // been run; actual savings depend on compiler optimizer settings.
}
