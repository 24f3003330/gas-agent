// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.13;

import {Owned} from "./utils/Owned.sol";
import {IFrax} from "./interfaces/IFrax.sol";
import {ILadle} from "vault-interfaces/ILadle.sol";
import {IPool} from "yieldspace-interfaces/IPool.sol";
import {IFYToken} from "vault-interfaces/IFYToken.sol";
import {ICauldron} from "vault-interfaces/ICauldron.sol";
import {IFraxAMOMinter} from "./interfaces/IFraxAMOMinter.sol";
import {CastU256U128} from "yield-utils-v2/contracts/cast/CastU256U128.sol";
import {CastU128I128} from "yield-utils-v2/contracts/cast/CastU128I128.sol";

/// @title YieldSpaceAMO
/// @notice Frax AMO that mints and burns fyFRAX against FRAX collateral through the Yield Protocol,
/// and manages FRAX/fyFRAX liquidity in YieldSpace pools.
contract YieldSpaceAMO is Owned {
    using CastU256U128 for uint256;
    using CastU128I128 for uint128;

    /// @notice Ilk identifier of FRAX in the Yield Protocol
    bytes6 public constant FRAX_ILK_ID = 0x313800000000;

    struct Series {
        bytes12 vaultId;
        IFYToken fyToken;
        IPool pool;
        uint96 maturity;
    }

    IFrax private immutable FRAX;
    IFraxAMOMinter private amoMinter;
    address public timelockAddress;
    address public custodianAddress;

    ILadle public ladle;
    ICauldron public immutable cauldron;
    address public immutable fraxJoin;

    mapping(bytes6 => Series) public series;
    bytes6[] internal _seriesIterator;

    uint256 public currentAMOmintedFRAX;
    uint256 public currentAMOmintedFyFRAX;

    event LiquidityAdded(uint256 fraxUsed, uint256 poolMinted);
    event LiquidityRemoved(uint256 fraxReceived, uint256 poolBurned);
    event RatesIncreased(uint256 fraxUsed, uint256 fraxReceived);
    event RatesDecreased(uint256 fraxUsed, uint256 fraxReceived);
    event AMOMinterSet(address amoMinterAddress);
    event LadleSet(address ladleAddress);
    event SeriesAdded(bytes6 seriesId);
    event SeriesRemoved(bytes6 seriesId);

    /// @dev Restricts a function to the owner or the timelock
    modifier onlyByOwnGov() {
        require(msg.sender == timelockAddress || msg.sender == owner, "Not owner or timelock");
        _;
    }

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
        cauldron = ILadle(_yieldLadle).cauldron();
        fraxJoin = _yieldFraxJoin;

        currentAMOmintedFRAX = 0;
        currentAMOmintedFyFRAX = 0;
    }

    /* ========== VIEWS ========== */

    /// @notice Distribution of the AMO's assets for a series
    /// @return allocations [FRAX held, FRAX as collateral, FRAX in LP, fyFRAX held, fyFRAX in LP, LP tokens held]
    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory allocations) {
        Series memory _series = _getSeries(seriesId);

        uint256 supply = _series.pool.totalSupply();
        uint256 poolBalance = _series.pool.balanceOf(address(this));

        allocations[0] = FRAX.balanceOf(address(this));
        allocations[1] = cauldron.balances(_series.vaultId).ink;
        allocations[3] = _series.fyToken.balanceOf(address(this));
        if (supply > 0) {
            allocations[2] = (FRAX.balanceOf(address(_series.pool)) * poolBalance) / supply;
            allocations[4] = (_series.fyToken.balanceOf(address(_series.pool)) * poolBalance) / supply;
        }
        allocations[5] = poolBalance;
    }

    /// @notice Value in FRAX of an amount of fyFRAX of a given series
    /// @dev Before maturity, fyFRAX covered by the vault debt is valued at par, and any surplus at the pool price
    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        Series memory _series = series[seriesId];

        if (block.timestamp > _series.maturity) return fyFraxAmount;

        uint256 debt = cauldron.balances(_series.vaultId).art;
        if (debt > fyFraxAmount) return fyFraxAmount;

        try _series.pool.sellFYTokenPreview((fyFraxAmount - debt).u128()) returns (uint128 fraxBought) {
            fraxAmount = debt + fraxBought;
        } catch {
            fraxAmount = debt;
        }
    }

    /// @notice Total value of the AMO's holdings, in FRAX
    function currentFrax() public view returns (uint256 fraxAmount) {
        fraxAmount = FRAX.balanceOf(address(this));

        uint256 length = _seriesIterator.length;
        for (uint256 i; i < length; ++i) {
            fraxAmount += _seriesValue(_seriesIterator[i]);
        }
    }

    /// @notice Value of the AMO's holdings, in FRAX and in collateral
    function dollarBalances() public view returns (uint256 valueAsFrax, uint256 valueAsCollateral) {
        valueAsFrax = currentFrax();
        valueAsCollateral = (valueAsFrax * FRAX.global_collateral_ratio()) / 1e6;
    }

    /// @notice Identifiers of all the registered series
    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        seriesIterator_ = _seriesIterator;
    }

    /* ========== SERIES MANAGEMENT ========== */

    /// @notice Register a series and build a vault for it
    function addSeries(
        bytes6 seriesId,
        IFYToken fyToken,
        IPool pool
    ) public onlyByOwnGov {
        require(address(ladle.pools(seriesId)) == address(pool), "Mismatched pool");
        require(address(cauldron.series(seriesId).fyToken) == address(fyToken), "Mismatched fyToken");

        (bytes12 vaultId, ) = ladle.build(seriesId, FRAX_ILK_ID, 0);
        series[seriesId] = Series({
            vaultId: vaultId,
            fyToken: fyToken,
            pool: pool,
            maturity: uint96(fyToken.maturity())
        });
        _seriesIterator.push(seriesId);

        emit SeriesAdded(seriesId);
    }

    /// @notice Remove a series for which the AMO holds neither fyFRAX nor LP tokens
    /// @param seriesIndex Position of `seriesId` in the series iterator
    function removeSeries(bytes6 seriesId, uint256 seriesIndex) public onlyByOwnGov {
        Series memory _series = _getSeries(seriesId);
        require(
            seriesIndex < _seriesIterator.length && _seriesIterator[seriesIndex] == seriesId,
            "Index mismatch"
        );
        require(_series.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(_series.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");

        delete series[seriesId];

        _seriesIterator[seriesIndex] = _seriesIterator[_seriesIterator.length - 1];
        _seriesIterator.pop();

        emit SeriesRemoved(seriesId);
    }

    /* ========== MINT AND BURN ========== */

    /// @notice Obtain fyFRAX in the AMO, minting only what is not already held
    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount) public onlyByOwnGov returns (uint128 fyFraxMinted) {
        Series memory _series = _getSeries(seriesId);
        fyFraxMinted = _mintFyFrax(_series, address(this), fraxAmount);
    }

    /// @notice Burn fyFRAX held by the AMO to recover FRAX
    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount)
        public
        onlyByOwnGov
        returns (uint256 fraxAmount, uint128 fyFraxStored)
    {
        Series memory _series = _getSeries(seriesId);
        (fraxAmount, fyFraxStored) = _burnFyFrax(_series, address(this), fyFraxAmount);
    }

    /* ========== RATES ========== */

    /// @notice Increase the pool interest rate by selling fyFRAX for FRAX
    function increaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived) {
        Series memory _series = _getSeries(seriesId);

        _mintFyFrax(_series, address(_series.pool), fraxAmount);
        fraxReceived = _series.pool.sellFYToken(address(this), minFraxReceived);

        emit RatesIncreased(fraxAmount, fraxReceived);
    }

    /// @notice Decrease the pool interest rate by buying fyFRAX with FRAX, then burning it
    function decreaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFyFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series memory _series = _getSeries(seriesId);

        FRAX.transfer(address(_series.pool), fraxAmount);
        uint128 fyFraxBought = _series.pool.sellBase(address(this), minFyFraxReceived);
        (fraxReceived, fyFraxStored) = _burnFyFrax(_series, address(this), fyFraxBought);

        emit RatesDecreased(fraxAmount, fraxReceived);
    }

    /* ========== LIQUIDITY ========== */

    /// @notice Provide FRAX and fyFRAX liquidity to the pool
    function addLiquidityToAMM(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 fyFraxAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxUsed, uint256 poolMinted) {
        Series memory _series = _getSeries(seriesId);

        _mintFyFrax(_series, address(_series.pool), fyFraxAmount);
        FRAX.transfer(address(_series.pool), fraxAmount);
        (fraxUsed, , poolMinted) = _series.pool.mint(address(this), address(this), minRatio, maxRatio);

        emit LiquidityAdded(fraxUsed, poolMinted);
    }

    /// @notice Remove liquidity from the pool and burn the fyFRAX obtained
    /// @return fraxReceived FRAX recovered by burning the fyFRAX, excluding the FRAX sent directly by the pool
    /// @return fyFraxStored Surplus fyFRAX kept by the AMO
    function removeLiquidityFromAMM(
        bytes6 seriesId,
        uint256 poolAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series memory _series = _getSeries(seriesId);

        _series.pool.transfer(address(_series.pool), poolAmount);
        (, , uint256 fyFraxObtained) = _series.pool.burn(address(this), address(this), minRatio, maxRatio);
        (fraxReceived, fyFraxStored) = _burnFyFrax(_series, address(this), fyFraxObtained.u128());

        emit LiquidityRemoved(fraxReceived, poolAmount);
    }

    /* ========== GOVERNANCE ========== */

    /// @notice Set the AMO minter and adopt its timelock
    function setAMOMinter(IFraxAMOMinter _amoMinter) external onlyByOwnGov {
        amoMinter = _amoMinter;

        timelockAddress = _amoMinter.timelock_address();
        require(timelockAddress != address(0), "Invalid timelock");

        emit AMOMinterSet(address(_amoMinter));
    }

    /// @notice Set the Yield Protocol Ladle
    function setLadle(ILadle _ladle) external onlyByOwnGov {
        ladle = _ladle;
        emit LadleSet(address(_ladle));
    }

    /// @notice Execute an arbitrary call. Failures are reported in the return values, not reverted.
    function execute(
        address to,
        uint256 value,
        bytes calldata data
    ) external onlyByOwnGov returns (bool, bytes memory) {
        (bool success, bytes memory result) = to.call{value: value}(data);
        return (success, result);
    }

    /* ========== INTERNAL ========== */

    /// @dev Load a series, reverting if it isn't registered
    function _getSeries(bytes6 seriesId) internal view returns (Series memory _series) {
        _series = series[seriesId];
        require(_series.vaultId != bytes12(0), "Series not found");
    }

    /// @dev FRAX value of the AMO's pool position and fyFRAX holdings for one series
    function _seriesValue(bytes6 seriesId) internal view returns (uint256) {
        Series memory _series = series[seriesId];

        uint256 supply = _series.pool.totalSupply();
        uint256 poolShare = supply == 0 ? 0 : (1e18 * _series.pool.balanceOf(address(this))) / supply;

        uint256 fraxInLP = (FRAX.balanceOf(address(_series.pool)) * poolShare) / 1e18;
        uint256 fyFraxTotal = _series.fyToken.balanceOf(address(this)) +
            (_series.fyToken.balanceOf(address(_series.pool)) * poolShare) / 1e18;

        return fraxInLP + fraxValue(seriesId, fyFraxTotal);
    }

    /// @dev Deliver `fraxAmount` of fyFRAX to `to`, using the AMO's balance first and borrowing the rest
    /// against FRAX collateral
    function _mintFyFrax(
        Series memory _series,
        address to,
        uint128 fraxAmount
    ) internal returns (uint128 fyFraxMinted) {
        uint256 held = _series.fyToken.balanceOf(address(this));
        uint128 used = held < fraxAmount ? held.u128() : fraxAmount;
        fyFraxMinted = fraxAmount - used;

        if (used > 0 && to != address(this)) {
            _series.fyToken.transfer(to, used);
        }

        if (fyFraxMinted > 0) {
            // The Join picks up the FRAX sent to it as collateral
            FRAX.transfer(fraxJoin, fyFraxMinted);
            int128 amount = fyFraxMinted.i128();
            ladle.pour(_series.vaultId, to, amount, amount);
        }
    }

    /// @dev After maturity, redeem fyFRAX for FRAX. Before maturity, repay as much vault debt as possible,
    /// withdrawing the matching collateral, and keep any surplus fyFRAX.
    function _burnFyFrax(
        Series memory _series,
        address to,
        uint128 fyFraxAmount
    ) internal returns (uint256 fraxAmount, uint128 fyFraxStored) {
        if (block.timestamp > _series.maturity) {
            _series.fyToken.transfer(address(_series.fyToken), fyFraxAmount);
            fraxAmount = _series.fyToken.redeem(to, fyFraxAmount);
        } else {
            uint128 debt = cauldron.balances(_series.vaultId).art;
            uint128 repaid = debt < fyFraxAmount ? debt : fyFraxAmount;
            fraxAmount = repaid;
            fyFraxStored = fyFraxAmount - repaid;

            if (repaid > 0) {
                // fyFRAX held by its own contract is burned first, so no approval is needed
                _series.fyToken.transfer(address(_series.fyToken), repaid);
                int128 amount = repaid.i128();
                ladle.pour(_series.vaultId, to, -amount, -amount);
            }
        }
    }
}
