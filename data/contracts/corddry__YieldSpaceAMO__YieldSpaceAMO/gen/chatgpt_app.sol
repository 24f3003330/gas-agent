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

contract YieldSpaceAMO is Owned {
    using CastU256U128 for uint256;
    using CastU128I128 for uint128;

    bytes6 public constant FRAX_ILK_ID = 0x313800000000;

    struct Series {
        bytes12 vaultId;
        IFYToken fyToken;
        IPool pool;
        uint96 maturity;
    }

    address public timelockAddress;
    address public custodianAddress;
    ILadle public ladle;
    ICauldron public immutable cauldron;
    address public immutable fraxJoin;
    mapping(bytes6 => Series) public series;
    uint256 public currentAMOmintedFRAX;
    uint256 public currentAMOmintedFyFRAX;

    IFrax public immutable FRAX;
    IFraxAMOMinter public amoMinter;
    bytes6[] internal _seriesIterator;

    event LiquidityAdded(uint256 fraxUsed, uint256 poolMinted);
    event LiquidityRemoved(uint256 fraxReceived, uint256 poolBurned);
    event RatesIncreased(uint256 fraxUsed, uint256 fraxReceived);
    event RatesDecreased(uint256 fraxUsed, uint256 fraxReceived);
    event AMOMinterSet(address amoMinterAddress);
    event LadleSet(address ladleAddress);
    event SeriesAdded(bytes6 seriesId);
    event SeriesRemoved(bytes6 seriesId);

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
        cauldron = ladle.cauldron();
        fraxJoin = _yieldFraxJoin;
    }

    modifier onlyByOwnGov() {
        require(msg.sender == owner || msg.sender == timelockAddress, "Not owner or timelock");
        _;
    }

    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory allocations) {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        allocations[0] = FRAX.balanceOf(address(this));
        (, allocations[1],) = cauldron.balances(s.vaultId);
        uint256 supply = s.pool.totalSupply();
        if (supply != 0) {
            uint256 lp = s.pool.balanceOf(address(this));
            allocations[2] = FRAX.balanceOf(address(s.pool)) * lp / supply;
            allocations[4] = s.fyToken.balanceOf(address(s.pool)) * lp / supply;
        }
        allocations[3] = s.fyToken.balanceOf(address(this));
        allocations[5] = s.pool.balanceOf(address(this));
    }

    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        Series storage s = series[seriesId];
        if (block.timestamp > s.maturity) return fyFraxAmount;
        (uint128 debt,) = cauldron.debt(s.vaultId);
        if (debt > fyFraxAmount) return fyFraxAmount;
        uint256 surplus = fyFraxAmount - debt;
        fraxAmount = debt;
        try s.pool.sellFYTokenPreview(surplus) returns (uint128 received) {
            fraxAmount += received;
        } catch {}
    }

    function currentFrax() public view returns (uint256 fraxAmount) {
        fraxAmount = FRAX.balanceOf(address(this));
        for (uint256 i; i < _seriesIterator.length; ++i) {
            Series storage s = series[_seriesIterator[i]];
            uint256 supply = s.pool.totalSupply();
            if (supply == 0) continue;
            uint256 share = 1e18 * s.pool.balanceOf(address(this)) / supply;
            fraxAmount += FRAX.balanceOf(address(s.pool)) * share / 1e18;
            uint256 fyAmount = s.fyToken.balanceOf(address(this))
                + s.fyToken.balanceOf(address(s.pool)) * share / 1e18;
            fraxAmount += fraxValue(_seriesIterator[i], fyAmount);
        }
    }

    function dollarBalances() public view returns (uint256 valueAsFrax, uint256 valueAsCollateral) {
        valueAsFrax = currentFrax();
        valueAsCollateral = valueAsFrax * FRAX.global_collateral_ratio() / 1e6;
    }

    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        return _seriesIterator;
    }

    function addSeries(bytes6 seriesId, IFYToken fyToken, IPool pool) public onlyByOwnGov {
        require(address(ladle.pools(seriesId)) == address(pool), "Mismatched pool");
        require(address(cauldron.series(seriesId)) == address(fyToken), "Mismatched fyToken");
        bytes12 vaultId = ladle.build(seriesId, FRAX_ILK_ID, 0);
        series[seriesId] = Series(vaultId, fyToken, pool, fyToken.maturity());
        _seriesIterator.push(seriesId);
        emit SeriesAdded(seriesId);
    }

    function removeSeries(bytes6 seriesId, uint256 seriesIndex) public onlyByOwnGov {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        require(_seriesIterator[seriesIndex] == seriesId, "Index mismatch");
        require(s.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(s.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");
        delete series[seriesId];
        _seriesIterator[seriesIndex] = _seriesIterator[_seriesIterator.length - 1];
        _seriesIterator.pop();
        emit SeriesRemoved(seriesId);
    }

    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount) public onlyByOwnGov returns (uint128 fyFraxMinted) {}
    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount) public onlyByOwnGov returns (uint256 fraxAmount, uint128 fyFraxStored) {}
    function increaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFraxReceived) public onlyByOwnGov returns (uint256 fraxReceived) {}
    function decreaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFyFraxReceived) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {}
    function addLiquidityToAMM(bytes6 seriesId, uint128 fraxAmount, uint128 fyFraxAmount, uint256 minRatio, uint256 maxRatio) public onlyByOwnGov returns (uint256 fraxUsed, uint256 poolMinted) {}
    function removeLiquidityFromAMM(bytes6 seriesId, uint256 poolAmount, uint256 minRatio, uint256 maxRatio) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {}
    function setAMOMinter(IFraxAMOMinter _amoMinter) external onlyByOwnGov {}
    function setLadle(ILadle _ladle) external onlyByOwnGov {}
    function execute(address to, uint256 value, bytes calldata data) external onlyByOwnGov returns (bool, bytes memory) {}
}
