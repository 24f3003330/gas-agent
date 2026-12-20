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

    uint256 private constant VOL_MULTIPLIER =
        uint256(365 * 1e19) / 175;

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
        impliedVol = FixedPointMathLib.sqrt(
            _getLogRatio(secondsAgo, false) * VOL_MULTIPLIER
        );
    }

    function getImpliedFunding(uint32 secondsAgo)
        public
        view
        returns (uint256 impliedFunding)
    {
        impliedFunding = (_getLogRatio(secondsAgo, true) * 10) / 175;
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

    function _getLogRatio(uint32 secondsAgo, bool isFunding)
        private
        view
        returns (uint256)
    {
        uint256 squeethEth = _fetchSqueethTwap(secondsAgo);
        uint256 ethUsd = _fetchEthTwap(secondsAgo);

        if (ethUsd > squeethEth || (isFunding && ethUsd == 0)) {
            return 0;
        }

        return uint256(
            FixedPointMathLib.ln(squeethEth.divWadDown(ethUsd))
        );
    }

    function _fetchSqueethTwap(uint32 secondsAgo)
        internal
        view
        returns (uint256)
    {
        uint256 rawPrice = _fetchQuote(
            squeethPool,
            secondsAgo,
            uint128(1e22),
            squeeth,
            weth
        );

        return rawPrice.divWadDown(
            squeethController.normalizationFactor()
        );
    }

    function _fetchEthTwap(uint32 secondsAgo)
        internal
        view
        returns (uint256)
    {
        return _fetchQuote(
            wethPool,
            secondsAgo,
            uint128(1e30),
            weth,
            usdc
        );
    }

    function _fetchQuote(
        address pool,
        uint32 secondsAgo,
        uint128 baseAmount,
        address baseToken,
        address quoteToken
    )
        private
        view
        returns (uint256)
    {
        return OracleLibrary.getQuoteAtTick(
            OracleLibrary.consultArithmeticMeanTick(
                pool,
                secondsAgo
            ),
            baseAmount,
            baseToken,
            quoteToken
        );
    }
}

// Shared logarithm and quote calculation paths reduce source-level
// duplication and target smaller deployed bytecode.
// Preserves the distinct zero-denominator handling of both functions.
// Assumes FixedPointMathLib.sqrt(0) returns zero without reverting.
// Actual deployment and execution gas savings depend on compiler
// optimization settings and library implementations.
// Compilation, behavioral equivalence, and gas savings have not
// been verified against the project's dependencies or test suite.
