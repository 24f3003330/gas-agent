// SPDX-License-Identifier: MIT
pragma solidity 0.8.13;

// ====================================================================
// |     ______                   _______                             |
// |    / _____________ __  __   / ____(_____  ____ _____  ________   |
// |   / /_  / ___/ __ `| |/_/  / /_  / / __ \/ __ `/ __ \/ ___/ _ \  |
// |  / __/ / /  / /_/ _>  <   / __/ / / / / /_/ / / / / /__/  __/  |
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
    uint256 private constant ONE_E18 = 1e18;
    uint256 private constant GCR_DENOM = 1e6;

    /* =========== DATA TYPES =========== */
    struct Series {
        bytes12 vaultId; // AMO's debt & collateral record for this series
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
    uint256 public currentAMOmintedFRAX;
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
        timelockAddress = amoMinter.timelock_address();

        ladle = ILadle(_yieldLadle);
        cauldron = ICauldron(ladle.cauldron());
        fraxJoin = _yieldFraxJoin;

        currentAMOmintedFRAX = 0;
        currentAMOmintedFyFRAX = 0;
    }

    /* ============== MODIFIERS ============== */
    modifier onlyByOwnGov() {
        require(msg.sender == timelockAddress || msg.sender == owner, "Not owner or timelock");
        _;
    }

    modifier onlyByMinter() {
        require(msg.sender == address(amoMinter), "Not minter");
        _;
    }

    /* ================ VIEWS ================ */

    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        uint256 supply = s.pool.totalSupply();
        uint256 poolBalance = s.pool.balanceOf(address(this));
        uint256 fraxInContract = FRAX.balanceOf(address(this));
        uint256 fraxAsCollateral = cauldron.balances(s.vaultId).ink;

        uint256 fraxInLP;
        uint256 fyFraxInLP;
        if (supply != 0) {
            uint256 share = (ONE_E18 * poolBalance) / supply;
            fraxInLP = (FRAX.balanceOf(address(s.pool)) * share) / ONE_E18;
            fyFraxInLP = (s.fyToken.balanceOf(address(s.pool)) * share) / ONE_E18;
        }

        uint256 fyFraxInContract = s.fyToken.balanceOf(address(this));
        uint256 LPOwned = poolBalance;

        return [
            fraxInContract,
            fraxAsCollateral,
            fraxInLP,
            fyFraxInContract,
            fyFraxInLP,
            LPOwned
        ];
    }

    /// @notice Return the Frax value of a fyFrax amount, considering a debt repayment if possible.
    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        Series storage s = series[seriesId];

        if (block.timestamp > s.maturity) {
            fraxAmount = fyFraxAmount;
        } else {
            uint256 debt = cauldron.balances(s.vaultId).art;
            if (debt > fyFraxAmount) {
                fraxAmount = fyFraxAmount;
            } else {
                try s.pool.sellFYTokenPreview((fyFraxAmount - debt).u128()) returns (uint128 bought) {
                    fraxAmount = debt + bought;
                } catch (bytes memory) {
                    fraxAmount = debt;
                }
            }
        }
    }

    /// @notice Return the value of all AMO assets in Frax terms.
    function currentFrax() public view returns (uint256 fraxAmount) {
        fraxAmount = FRAX.balanceOf(address(this));

        uint256 activeSeries = _seriesIterator.length;
        for (uint256 i = 0; i < activeSeries; ) {
            Series storage s = series[_seriesIterator[i]];
            uint256 supply = s.pool.totalSupply();
            if (supply != 0) {
                uint256 poolShare = (ONE_E18 * s.pool.balanceOf(address(this))) / supply;

                // Frax in LP
                fraxAmount += (FRAX.balanceOf(address(s.pool)) * poolShare) / ONE_E18;

                // fyFrax in contract + LP
                uint256 fyFraxAmt = s.fyToken.balanceOf(address(this));
                fyFraxAmt += (s.fyToken.balanceOf(address(s.pool)) * poolShare) / ONE_E18;

                fraxAmount += fraxValue(_seriesIterator[i], fyFraxAmt);
            }
            unchecked {
                ++i;
            }
        }
    }

    /// @notice returns the collateral balance of the AMO for calculating FRAX’s global collateral ratio
    function dollarBalances() public view returns (uint256 valueAsFrax, uint256 valueAsCollateral) {
        valueAsFrax = currentFrax();
        valueAsCollateral = (valueAsFrax * FRAX.global_collateral_ratio()) / GCR_DENOM;
    }

    /// @notice returns entire _seriesIterator array.
    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        seriesIterator_ = _seriesIterator;
    }

    /* ========= RESTRICTED FUNCTIONS ======== */
    function addSeries(
        bytes6 seriesId,
        IFYToken fyToken,
        IPool pool
    ) public onlyByOwnGov {
        require(ladle.pools(seriesId) == address(pool), "Mismatched pool");
        require(cauldron.series(seriesId).fyToken == fyToken, "Mismatched fyToken");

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

    function removeSeries(bytes6 seriesId, uint256 seriesIndex) public onlyByOwnGov {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        require(seriesId == _seriesIterator[seriesIndex], "Index mismatch");
        require(s.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(s.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");

        delete series[seriesId];

        uint256 len = _seriesIterator.length;
        if (seriesIndex < len - 1) {
            _seriesIterator[seriesIndex] = _seriesIterator[len - 1];
        }
        unchecked {
            _seriesIterator.pop();
        }
        emit SeriesRemoved(seriesId);
    }

    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount) public onlyByOwnGov returns (uint128 fyFraxMinted) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        fyFraxMinted = _mintFyFrax(s, address(this), fraxAmount);
    }

    function _mintFyFrax(
        Series storage s,
        address to,
        uint128 fraxAmount
    ) internal returns (uint128 fyFraxMinted) {
        uint128 fyFraxAvailable = s.fyToken.balanceOf(address(this)).u128();

        if (fyFraxAvailable > fraxAmount) {
            s.fyToken.transfer(to, fraxAmount);
        } else if (fyFraxAvailable > 0) {
            fyFraxMinted = fraxAmount - fyFraxAvailable;
            s.fyToken.transfer(to, fyFraxAvailable);
        } else {
            fyFraxMinted = fraxAmount;
        }

        if (fyFraxMinted > 0) {
            int128 mintAmt = fyFraxMinted.i128();
            FRAX.transfer(fraxJoin, fyFraxMinted);
            ladle.pour(s.vaultId, to, mintAmt, mintAmt);
        }
    }

    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount)
        public
        onlyByOwnGov
        returns (uint256 fraxAmount, uint128 fyFraxStored)
    {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        (fraxAmount, fyFraxStored) = _burnFyFrax(s, address(this), fyFraxAmount);
    }

    function _burnFyFrax(
        Series storage s,
        address to,
        uint128 fyFraxAmount
    ) internal returns (uint256 fraxAmount, uint128 fyFraxStored) {
        if (s.maturity < block.timestamp) {
            s.fyToken.transfer(address(s.fyToken), fyFraxAmount);
            fraxAmount = s.fyToken.redeem(to, fyFraxAmount);
        } else {
            uint256 debt = cauldron.balances(s.vaultId).art;
            if (debt > fyFraxAmount) {
                fraxAmount = fyFraxAmount;
                fyFraxStored = 0;
            } else {
                fraxAmount = debt;
                fyFraxStored = (fyFraxAmount - uint128(debt)).u128();
            }
            ladle.pour(s.vaultId, to, -(fraxAmount.u128().i128()), -(fraxAmount.u128().i128()));
        }
    }

    function increaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        _mintFyFrax(s, address(s.pool), fraxAmount);
        fraxReceived = s.pool.sellFYToken(address(this), minFraxReceived);
        emit RatesIncreased(fraxAmount, fraxReceived);
    }

    function decreaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFyFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        FRAX.transfer(address(s.pool), fraxAmount);
        uint256 fyFraxReceived = s.pool.sellBase(address(this), minFyFraxReceived);
        (fraxReceived, fyFraxStored) = _burnFyFrax(s, address(this), fyFraxReceived.u128());

        emit RatesDecreased(fraxAmount, fraxReceived);
    }

    function addLiquidityToAMM(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 fyFraxAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxUsed, uint256 poolMinted) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        _mintFyFrax(s, address(s.pool), fyFraxAmount);
        FRAX.transfer(address(s.pool), fraxAmount);
        (fraxUsed, , poolMinted) = s.pool.mint(address(this), address(this), minRatio, maxRatio);
        emit LiquidityAdded(fraxUsed, poolMinted);
    }

    function removeLiquidityFromAMM(
        bytes6 seriesId,
        uint256 poolAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        s.pool.transfer(address(s.pool), poolAmount);
        (, , uint256 fyFraxAmount) = s.pool.burn(address(this), address(this), minRatio, maxRatio);
        (fraxReceived, fyFraxStored) = _burnFyFrax(s, address(this), fyFraxAmount.u128());
        emit LiquidityRemoved(fraxReceived, poolAmount);
    }

    /* === RESTRICTED GOVERNANCE FUNCTIONS === */
    function setAMOMinter(IFraxAMOMinter _amoMinter) external onlyByOwnGov {
        amoMinter = _amoMinter;
        timelockAddress = _amoMinter.timelock_address();
        require(timelockAddress != address(0), "Invalid timelock");
        emit AMOMinterSet(address(_amoMinter));
    }

    function setLadle(ILadle _ladle) external onlyByOwnGov {
        ladle = _ladle;
        emit LadleSet(address(_ladle));
    }

    function execute(
        address to,
        uint256 value,
        bytes calldata data
    ) external onlyByOwnGov returns (bool, bytes memory) {
        (bool success, bytes memory result) = to.call{value: value}(data);
        return (success, result);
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
