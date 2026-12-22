// SPDX-License-Identifier: MIT
pragma solidity 0.8.13;

// ====================================================================
// |     ______                   _______                             |
// |    / _____________ __  __   / ____(_____  ____ _____  ________   |
// |   / /_  / ___/ __ `| |/_/  / /_  / / __ \/ __ `/ __ \/ ___/ _ \  |
// |  / __/ / /  / /_/ _>  <   / __/ / / / / / /_/ / / / / /__/  __/  |
// | /_/   /_/   \__,_/_/|_|  /_/   /_/_/ /_/\__,_/_/ /_/\___/\___/   |
// |                                                                  |
// ====================================================================
// ========================== YieldSpaceAMO ===========================
// ====================================================================
// Frax Finance: https://github.com/FraxFinance

// Primary Author(s)
// Jack Corddry: https://github.com/corddry
// Sam Kazemian: https://github.com/samkazemian
// Dennett: https://github.com/denett
// Alberto Cuesta Cañada: https://github.com/alcueca
// Devtooligan: https://github.com/devtooligan

import {Owned} from "./utils/Owned.sol";
import {IFrax} from "./interfaces/IFrax.sol";
import {ILadle} from "vault-interfaces/ILadle.sol";
import {IPool} from "yieldspace-interfaces/IPool.sol";
import {IFYToken} from "vault-interfaces/IFYToken.sol";
import {ICauldron} from "vault-interfaces/ICauldron.sol";
import {IFraxAMOMinter} from "./interfaces/IFraxAMOMinter.sol";
import {CastU256U128} from "yield-utils-v2/contracts/cast/CastU256U128.sol";
import {CastU128I128} from "yield-utils-v2/contracts/cast/CastU128I128.sol";

contract YieldSpaceAMO is Owned {
    using CastU256U128 for uint256;
    using CastU128I128 for uint128;

    /* =========== CONSTANTS =========== */
    bytes6 public constant FRAX_ILK_ID = 0x313800000000;

    /* =========== DATA TYPES =========== */
    struct Series {
        bytes12 vaultId; /// @notice The AMO's debt & collateral record for this series
        IFYToken fyToken;
        IPool pool;
        uint96 maturity;
    }

    /* =========== STATE VARIABLES =========== */

    // Frax
    IFrax private immutable FRAX;
    IFraxAMOMinter private amoMinter;
    address public timelockAddress;
    address public custodianAddress;

    // Yield Protocol
    ILadle public ladle;
    ICauldron public immutable cauldron;
    address public immutable fraxJoin;
    mapping(bytes6 => Series) public series;
    bytes6[] internal _seriesIterator;

    // AMO
    uint256 public currentAMOmintedFRAX; /// @notice The amount of FRAX tokens minted by the AMO
    uint256 public currentAMOmintedFyFRAX;

    /* ============= CONSTRUCTOR ============= */
    constructor(
        address _ownerAddress,
        address _amoMinterAddress,
        address _yieldLadle,
        address _yieldFraxJoin,
        address _frax
    ) Owned(_ownerAddress) {
        FRAX = IFrax(_frax);
        amoMinter = IFraxAMOMinter(_amoMinterAddress);
        timelockAddress = IFraxAMOMinter(_amoMinterAddress).timelock_address();

        ladle = ILadle(_yieldLadle);
        cauldron = ICauldron(ILadle(_yieldLadle).cauldron());
        fraxJoin = _yieldFraxJoin;
    }

    /* ============== MODIFIERS ============== */
    modifier onlyByOwnGov() {
        _checkOwnGov();
        _;
    }

    modifier onlyByMinter() {
        require(msg.sender == address(amoMinter), "Not minter");
        _;
    }

    function _checkOwnGov() private view {
        require(msg.sender == timelockAddress || msg.sender == owner, "Not owner or timelock");
    }

    function _checkSeriesExists(bytes12 vaultId) private pure {
        require(vaultId != bytes12(0), "Series not found");
    }

    /* ================ VIEWS ================ */

    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory allocations) {
        Series storage _series = series[seriesId];
        bytes12 vaultId = _series.vaultId;
        _checkSeriesExists(vaultId);
        IPool pool = _series.pool;
        uint256 supply = pool.totalSupply();
        // [0] Unallocated Frax
        allocations[0] = FRAX.balanceOf(address(this));
        // [1] Frax being used as collateral to borrow fyFrax
        allocations[1] = cauldron.balances(vaultId).ink;
        // [5] number of LP tokens
        uint256 lpOwned = pool.balanceOf(address(this));
        allocations[5] = lpOwned;
        IFYToken fyToken = _series.fyToken;
        // [3] fyFrax sitting in AMO, should be 0
        allocations[3] = fyToken.balanceOf(address(this));
        if (supply != 0) {
            // [2] The Frax our LP tokens can lay claim to
            allocations[2] = (FRAX.balanceOf(address(pool)) * lpOwned) / supply;
            // [4] fyFrax our LP can claim
            allocations[4] = (fyToken.balanceOf(address(pool)) * lpOwned) / supply;
        }
    }

    /// @notice Return the Frax value of a fyFrax amount, considering a debt repayment if possible.
    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        return _fraxValue(series[seriesId], fyFraxAmount);
    }

    function _fraxValue(Series storage _series, uint256 fyFraxAmount) private view returns (uint256 fraxAmount) {
        // After maturity, it's 1:1
        if (block.timestamp > _series.maturity) {
            fraxAmount = fyFraxAmount;
        } else {
            uint256 debt = cauldron.balances(_series.vaultId).art;
            if (debt > fyFraxAmount) {
                // For as long as there is debt, it's 1:1
                fraxAmount = fyFraxAmount;
            } else {
                uint256 surplus;
                unchecked {
                    surplus = fyFraxAmount - debt;
                }
                // The fyFrax over the debt, we would need to sell it.
                try _series.pool.sellFYTokenPreview(surplus.u128()) returns (uint128 fraxBought) {
                    fraxAmount = debt + fraxBought;
                } catch {
                    // If for some reason the fyFrax can't be sold, we value it at zero
                    fraxAmount = debt;
                }
            }
        }
    }

    /// @notice Return the value of all AMO assets in Frax terms.
    function currentFrax() public view returns (uint256 fraxAmount) {
        // Add value from Frax in the AMO
        fraxAmount = FRAX.balanceOf(address(this));

        // Add up the amount of FRAX in LP positions
        // Add up the value in Frax from all fyFRAX LP positions
        uint256 activeSeries = _seriesIterator.length;
        for (uint256 s; s < activeSeries; ) {
            Series storage _series = series[_seriesIterator[s]];
            IPool pool = _series.pool;
            uint256 supply = pool.totalSupply();
            uint256 poolShare = supply == 0 ? 0 : (1e18 * pool.balanceOf(address(this))) / supply;

            // Add value from Frax in LP positions
            fraxAmount += (FRAX.balanceOf(address(pool)) * poolShare) / 1e18;

            // Add value from fyFrax in the AMO and LP positions
            IFYToken fyToken = _series.fyToken;
            uint256 fyFraxAmount = fyToken.balanceOf(address(this));
            fyFraxAmount += (fyToken.balanceOf(address(pool)) * poolShare) / 1e18;
            fraxAmount += _fraxValue(_series, fyFraxAmount);

            unchecked {
                ++s;
            }
        }
    }

    /// @notice returns the collateral balance of the AMO for calculating FRAX’s global collateral ratio
    function dollarBalances() public view returns (uint256 valueAsFrax, uint256 valueAsCollateral) {
        valueAsFrax = currentFrax();
        valueAsCollateral = (valueAsFrax * FRAX.global_collateral_ratio()) / 1e6; // This assumes that FRAX.global_collateral_ratio() has 6 decimals
    }

    /// @notice returns entire _seriesIterator array.
    /// @dev Solcurity Standard https://github.com/Rari-Capital/solcurity:
    /// V9 - If it's a public array, is a separate function provided to return the full array
    /// Also useful for testing.
    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        seriesIterator_ = _seriesIterator;
    }

    /* ========= RESTRICTED FUNCTIONS ======== */
    /// @notice register a new series in the AMO
    /// @param seriesId the series being added
    function addSeries(
        bytes6 seriesId,
        IFYToken fyToken,
        IPool pool
    ) public onlyByOwnGov {
        ILadle _ladle = ladle;
        require(_ladle.pools(seriesId) == address(pool), "Mismatched pool");
        require(cauldron.series(seriesId).fyToken == fyToken, "Mismatched fyToken");

        (bytes12 vaultId, ) = _ladle.build(seriesId, FRAX_ILK_ID, 0);
        series[seriesId] = Series({
            vaultId: vaultId,
            fyToken: fyToken,
            pool: pool,
            maturity: uint96(fyToken.maturity()) // Will work for a while.
        });

        _seriesIterator.push(seriesId);

        emit SeriesAdded(seriesId);
    }

    /// @notice remove a new series in the AMO, to keep gas costs in place
    /// @param seriesId the series being removed
    /// @param seriesIndex the index in the _seriesIterator for the series being removed
    function removeSeries(bytes6 seriesId, uint256 seriesIndex) public onlyByOwnGov {
        Series storage _series = series[seriesId];
        _checkSeriesExists(_series.vaultId);
        require(seriesId == _seriesIterator[seriesIndex], "Index mismatch");
        require(_series.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(_series.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");

        delete series[seriesId];

        // Remove the seriesId from the iterator, by replacing for the tail and popping.
        uint256 lastIndex;
        unchecked {
            // The index check above guarantees the array is not empty
            lastIndex = _seriesIterator.length - 1;
        }
        if (seriesIndex < lastIndex) {
            _seriesIterator[seriesIndex] = _seriesIterator[lastIndex];
        }
        _seriesIterator.pop();

        emit SeriesRemoved(seriesId);
    }

    /// @notice mint fyFrax using FRAX as collateral 1:1 Frax to fyFrax
    /// @dev The Frax to work with needs to be in the AMO already.
    /// @param seriesId fyFrax series being minted
    /// @param fraxAmount amount of Frax being used to mint fyFrax at 1:1
    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount) public onlyByOwnGov returns (uint128 fyFraxMinted) {
        Series storage _series = series[seriesId];
        bytes12 vaultId = _series.vaultId;
        _checkSeriesExists(vaultId);
        fyFraxMinted = _mintFyFrax(vaultId, _series.fyToken, address(this), fraxAmount);
    }

    /// @notice mint fyFrax using FRAX as collateral 1:1 Frax to fyFrax
    /// @dev The Frax to work with needs to be in the AMO already.
    /// If there is any fyFrax in the AMO for the right series, it's used first.
    /// @param vaultId vault of the fyFrax series being minted
    /// @param fyToken fyFrax token of the series being minted
    /// @param to destination for the fyFrax
    /// @param fraxAmount amount of Frax being used to mint fyFrax at 1:1
    function _mintFyFrax(
        bytes12 vaultId,
        IFYToken fyToken,
        address to,
        uint128 fraxAmount
    ) internal returns (uint128 fyFraxMinted) {
        uint128 fyFraxAvailable = fyToken.balanceOf(address(this)).u128();

        if (fyFraxAvailable > fraxAmount) {
            // If we don't need to mint, then we don't do it.
            fyToken.transfer(to, fraxAmount);
        } else if (fyFraxAvailable > 0) {
            // We have some fyFrax, but we need to mint more.
            unchecked {
                fyFraxMinted = fraxAmount - fyFraxAvailable;
            }
            fyToken.transfer(to, fyFraxAvailable);
        } else {
            // We need to mint the whole lot
            fyFraxMinted = fraxAmount;
        }

        if (fyFraxMinted > 0) {
            int128 fyFraxMinted_ = fyFraxMinted.i128();
            //Transfer FRAX to the FRAX Join, add it as collateral, and borrow.
            FRAX.transfer(fraxJoin, fyFraxMinted);
            ladle.pour(vaultId, to, fyFraxMinted_, fyFraxMinted_);
        }
    }

    /// @notice recover Frax from an amount of fyFrax, repaying or redeeming.
    /// Before maturity, if there isn't enough debt to convert all the fyFrax into Frax, the surplus
    /// will be stored in the AMO. Calling this function after maturity will redeem the surplus.
    /// @dev The fyFrax to work with needs to be in the AMO already.
    /// @param seriesId fyFrax series being burned
    /// @param fyFraxAmount amount of fyFrax being burned
    /// @return fraxAmount amount of Frax recovered
    /// @return fyFraxStored amount of fyFrax stored in the AMO
    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount)
        public
        onlyByOwnGov
        returns (uint256 fraxAmount, uint128 fyFraxStored)
    {
        Series storage _series = series[seriesId];
        bytes12 vaultId = _series.vaultId;
        _checkSeriesExists(vaultId);

        (fraxAmount, fyFraxStored) = _burnFyFrax(vaultId, _series.fyToken, _series.maturity, fyFraxAmount);
    }

    /// @notice recover Frax from an amount of fyFrax, repaying or redeeming.
    /// Before maturity, if there isn't enough debt to convert all the fyFrax into Frax, the surplus
    /// will be stored in the AMO. Calling this function after maturity will redeem the surplus.
    /// @dev The fyFrax to work with needs to be in the AMO already.
    /// The recovered Frax is sent to the AMO.
    /// @param vaultId vault of the fyFrax series being burned
    /// @param fyToken fyFrax token of the series being burned
    /// @param maturity maturity of the series being burned
    /// @param fyFraxAmount amount of fyFrax being burned
    /// @return fraxAmount amount of Frax recovered
    /// @return fyFraxStored amount of fyFrax stored in the AMO
    function _burnFyFrax(
        bytes12 vaultId,
        IFYToken fyToken,
        uint256 maturity,
        uint128 fyFraxAmount
    ) internal returns (uint256 fraxAmount, uint128 fyFraxStored) {
        if (maturity < block.timestamp) {
            // At maturity, forget about debt and redeem at 1:1
            fyToken.transfer(address(fyToken), fyFraxAmount);
            fraxAmount = fyToken.redeem(address(this), fyFraxAmount);
        } else {
            // Before maturity, repay as much debt as possible, and keep any surplus fyFrax
            uint256 debt = cauldron.balances(vaultId).art;
            if (debt > fyFraxAmount) {
                fraxAmount = fyFraxAmount;
            } else {
                fraxAmount = debt;
                unchecked {
                    // debt <= fyFraxAmount, so the result fits in uint128
                    fyFraxStored = uint128(fyFraxAmount - debt);
                }
            }
            // When repaying with fyFrax, we don't need to approve anything
            // fraxAmount <= fyFraxAmount, so it fits in uint128
            int128 delta = -(uint128(fraxAmount).i128());
            ladle.pour(vaultId, address(this), delta, delta);
        }
    }

    /// @notice mint new fyFrax to sell into the AMM to push up rates
    /// @dev The Frax to work with needs to be in the AMO already.
    /// @param seriesId fyFrax series we are increasing the rates for
    /// @param fraxAmount amount of Frax being converted to fyFrax and sold
    /// @param minFraxReceived minimum amount of Frax to receive in the sale
    /// @return fraxReceived amount of Frax received in the sale
    function increaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived) {
        Series storage _series = series[seriesId];
        bytes12 vaultId = _series.vaultId;
        _checkSeriesExists(vaultId);

        // Mint fyFRAX into the pool, and sell it.
        IPool pool = _series.pool;
        _mintFyFrax(vaultId, _series.fyToken, address(pool), fraxAmount);
        fraxReceived = pool.sellFYToken(address(this), minFraxReceived);
        emit RatesIncreased(fraxAmount, fraxReceived);
    }

    /// @notice buy fyFrax from the AMO and burn it to push down rates
    /// @dev The Frax to work with needs to be in the AMO already.
    /// @param seriesId fyFrax series we are decreasing the rates for
    /// @param fraxAmount amount of Frax being sold for fyFrax
    /// @param minFyFraxReceived minimum amount of fyFrax in the sale
    /// @return fraxReceived amount of Frax received after selling and burning
    /// @return fyFraxStored amount of fyFrax stored in the AMO, if any
    function decreaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFyFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series memory _series = series[seriesId];
        _checkSeriesExists(_series.vaultId);

        //Transfer FRAX into the pool, sell it for fyFRAX into the fyFRAX contract, repay debt and withdraw FRAX collateral.
        FRAX.transfer(address(_series.pool), fraxAmount);

        uint256 fyFraxReceived = _series.pool.sellBase(address(this), minFyFraxReceived);
        (fraxReceived, fyFraxStored) = _burnFyFrax(
            _series.vaultId,
            _series.fyToken,
            _series.maturity,
            fyFraxReceived.u128()
        );

        emit RatesDecreased(fraxAmount, fraxReceived);
    }

    /// @notice mint fyFrax tokens, pair with FRAX and provide liquidity
    /// @dev The Frax to work with needs to be in the AMO already for both fraxAmount and fyFraxAmount
    /// @param seriesId fyFrax series we are adding liquidity for
    /// @param fraxAmount Frax being provided as liquidity
    /// @param fyFraxAmount amount of fyFrax being provided as liquidity - this amount of frax also needs to be in AMO already
    /// @param minRatio minimum Frax/fyFrax ratio accepted in the pool
    /// @param maxRatio maximum Frax/fyFrax ratio accepted in the pool
    /// @return fraxUsed amount of Frax used for minting, it could be less than `fraxAmount`
    /// @return poolMinted amount of pool tokens minted
    function addLiquidityToAMM(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 fyFraxAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxUsed, uint256 poolMinted) {
        Series storage _series = series[seriesId];
        bytes12 vaultId = _series.vaultId;
        _checkSeriesExists(vaultId);
        //Transfer FRAX into the pool. Transfer FRAX into the FRAX Join. Borrow fyFRAX into the pool. Add liquidity.
        IPool pool = _series.pool;
        _mintFyFrax(vaultId, _series.fyToken, address(pool), fyFraxAmount);
        FRAX.transfer(address(pool), fraxAmount);
        (fraxUsed, , poolMinted) = pool.mint(address(this), address(this), minRatio, maxRatio); //Second param receives remainder
        emit LiquidityAdded(fraxUsed, poolMinted);
    }

    /// @notice remove liquidity and burn fyTokens
    /// @dev The pool tokens to work with need to be in the AMO already.
    /// @param seriesId fyFrax series we are adding liquidity for
    /// @param poolAmount amount of pool tokens being removed as liquidity
    /// @param minRatio minimum Frax/fyFrax ratio accepted in the pool
    /// @param maxRatio maximum Frax/fyFrax ratio accepted in the pool
    /// @return fraxReceived amount of Frax received after removing liquidity and burning
    /// @return fyFraxStored amount of fyFrax stored in the AMO, if any
    function removeLiquidityFromAMM(
        bytes6 seriesId,
        uint256 poolAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series storage _series = series[seriesId];
        _checkSeriesExists(_series.vaultId);
        //Transfer pool tokens into the pool. Burn pool tokens, with the fyFRAX coming into this contract and then burned.
        //Instruct the Ladle to repay as much debt as fyFRAX from the burn, and withdraw the same amount of collateral.
        IPool pool = _series.pool;
        pool.transfer(address(pool), poolAmount);
        (, , uint256 fyFraxAmount) = pool.burn(address(this), address(this), minRatio, maxRatio);
        (fraxReceived, fyFraxStored) = _burnFyFrax(
            _series.vaultId,
            _series.fyToken,
            _series.maturity,
            fyFraxAmount.u128()
        );
        emit LiquidityRemoved(fraxReceived, poolAmount);
    }

    /* === RESTRICTED GOVERNANCE FUNCTIONS === */
    function setAMOMinter(IFraxAMOMinter _amoMinter) external onlyByOwnGov {
        amoMinter = _amoMinter;

        // Get the timelock addresses from the minter
        address timelock = _amoMinter.timelock_address();
        timelockAddress = timelock;

        // Make sure the new addresses are not address(0)
        require(timelock != address(0), "Invalid timelock");
        emit AMOMinterSet(address(_amoMinter));
    }

    /// @notice Replace the Ladle
    function setLadle(ILadle _ladle) external onlyByOwnGov {
        ladle = _ladle;

        emit LadleSet(address(_ladle));
    }

    /// @notice generic proxy
    function execute(
        address to,
        uint256 value,
        bytes calldata data
    ) external onlyByOwnGov returns (bool, bytes memory) {
        return to.call{value: value}(data);
    }

    /* ================ EVENTS =============== */
    event LiquidityAdded(uint256 fraxUsed, uint256 poolMinted);
    event LiquidityRemoved(uint256 fraxReceived, uint256 poolBurned);
    event RatesIncreased(uint256 fraxUsed, uint256 fraxReceived);
    event RatesDecreased(uint256 fraxUsed, uint256 fraxReceived);
    event AMOMinterSet(address amoMinterAddress);
    event LadleSet(address ladleAddress);
    event SeriesAdded(bytes6 seriesId);
    event SeriesRemoved(bytes6 seriesId);
}
