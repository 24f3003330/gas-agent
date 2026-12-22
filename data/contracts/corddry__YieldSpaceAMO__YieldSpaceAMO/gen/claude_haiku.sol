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

    IFrax private immutable FRAX;
    IFraxAMOMinter private amoMinter;
    address public timelockAddress;
    address public custodianAddress;
    ILadle public ladle;
    ICauldron public immutable cauldron;
    address public immutable fraxJoin;
    mapping(bytes6 => Series) public series;
    bytes6[] private _seriesIterator;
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
        timelockAddress = amoMinter.timelock_address();
        ladle = ILadle(_yieldLadle);
        cauldron = ILadle(_yieldLadle).cauldron();
        fraxJoin = _yieldFraxJoin;
        currentAMOmintedFRAX = 0;
        currentAMOmintedFyFRAX = 0;
    }

    /// @dev Reverts with "Series not found" if the series is not registered.
    function _getSeries(bytes6 seriesId) private view returns (Series memory s) {
        s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
    }

    function _min(uint128 a, uint128 b) private pure returns (uint128) {
        return a < b ? a : b;
    }

    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory allocations) {
        Series memory s = _getSeries(seriesId);
        uint256 totalSupply_ = s.pool.totalSupply();
        uint256 poolBalance = s.pool.balanceOf(address(this));

        allocations[0] = FRAX.balanceOf(address(this));
        allocations[1] = cauldron.balances(s.vaultId).ink;
        if (totalSupply_ > 0) {
            allocations[2] = (FRAX.balanceOf(address(s.pool)) * poolBalance) / totalSupply_;
            allocations[4] = (s.fyToken.balanceOf(address(s.pool)) * poolBalance) / totalSupply_;
        }
        allocations[3] = s.fyToken.balanceOf(address(this));
        allocations[5] = poolBalance;
    }

    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        return _fraxValue(series[seriesId], fyFraxAmount);
    }

    function _fraxValue(Series memory s, uint256 fyFraxAmount) internal view returns (uint256) {
        if (block.timestamp > s.maturity) {
            return fyFraxAmount;
        }
        uint256 debt = cauldron.balances(s.vaultId).art;
        if (debt > fyFraxAmount) {
            return fyFraxAmount;
        }
        uint256 surplus = fyFraxAmount - debt;
        try s.pool.sellFYTokenPreview(surplus.u128()) returns (uint128 fraxBought) {
            return debt + fraxBought;
        } catch {
            return debt;
        }
    }

    function currentFrax() public view returns (uint256 fraxAmount) {
        fraxAmount = FRAX.balanceOf(address(this));
        uint256 len = _seriesIterator.length;
        for (uint256 i; i < len; ++i) {
            Series memory s = series[_seriesIterator[i]];
            uint256 total = s.pool.totalSupply();
            uint256 fyFraxTotal = s.fyToken.balanceOf(address(this));
            if (total > 0) {
                uint256 poolShare = (1e18 * s.pool.balanceOf(address(this))) / total;
                fraxAmount += (FRAX.balanceOf(address(s.pool)) * poolShare) / 1e18;
                fyFraxTotal += (s.fyToken.balanceOf(address(s.pool)) * poolShare) / 1e18;
            }
            fraxAmount += _fraxValue(s, fyFraxTotal);
        }
    }

    function dollarBalances() public view returns (uint256 valueAsFrax, uint256 valueAsCollateral) {
        valueAsFrax = currentFrax();
        valueAsCollateral = (valueAsFrax * FRAX.global_collateral_ratio()) / 1e6;
    }

    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        seriesIterator_ = _seriesIterator;
    }

    function addSeries(bytes6 seriesId, IFYToken fyToken, IPool pool) public onlyByOwnGov {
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

    function removeSeries(bytes6 seriesId, uint256 seriesIndex) public onlyByOwnGov {
        Series storage s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        require(
            seriesIndex < _seriesIterator.length && _seriesIterator[seriesIndex] == seriesId,
            "Index mismatch"
        );
        require(s.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(s.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");

        delete series[seriesId];

        uint256 last = _seriesIterator.length - 1;
        _seriesIterator[seriesIndex] = _seriesIterator[last];
        _seriesIterator.pop();

        emit SeriesRemoved(seriesId);
    }

    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount)
        public
        onlyByOwnGov
        returns (uint128 fyFraxMinted)
    {
        Series memory s = _getSeries(seriesId);
        return _mintFyFrax(s, address(this), fraxAmount);
    }

    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount)
        public
        onlyByOwnGov
        returns (uint256 fraxAmount, uint128 fyFraxStored)
    {
        Series memory s = _getSeries(seriesId);
        return _burnFyFrax(s, address(this), fyFraxAmount);
    }

    function increaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFraxReceived)
        public
        onlyByOwnGov
        returns (uint256 fraxReceived)
    {
        Series memory s = _getSeries(seriesId);
        _mintFyFrax(s, address(s.pool), fraxAmount);
        fraxReceived = s.pool.sellFYToken(address(this), minFraxReceived);
        emit RatesIncreased(fraxAmount, fraxReceived);
    }

    function decreaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFyFraxReceived)
        public
        onlyByOwnGov
        returns (uint256 fraxReceived, uint256 fyFraxStored)
    {
        Series memory s = _getSeries(seriesId);
        FRAX.transfer(address(s.pool), fraxAmount);
        uint128 fyFraxOut = s.pool.sellBase(address(this), minFyFraxReceived);
        uint128 stored;
        (fraxReceived, stored) = _burnFyFrax(s, address(this), fyFraxOut);
        fyFraxStored = stored;
        emit RatesDecreased(fraxAmount, fraxReceived);
    }

    function addLiquidityToAMM(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 fyFraxAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxUsed, uint256 poolMinted) {
        Series memory s = _getSeries(seriesId);
        _mintFyFrax(s, address(s.pool), fyFraxAmount);
        FRAX.transfer(address(s.pool), fraxAmount);
        (uint256 baseIn, , uint256 minted) = s.pool.mint(address(this), address(this), minRatio, maxRatio);
        fraxUsed = baseIn;
        poolMinted = minted;
        emit LiquidityAdded(fraxUsed, poolMinted);
    }

    function removeLiquidityFromAMM(
        bytes6 seriesId,
        uint256 poolAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series memory s = _getSeries(seriesId);
        s.pool.transfer(address(s.pool), poolAmount);
        (uint256 baseOut, uint256 fyTokenOut, ) = s.pool.burn(address(this), address(this), minRatio, maxRatio);
        (uint256 burnedFrax, uint128 stored) = _burnFyFrax(s, address(this), fyTokenOut.u128());
        fraxReceived = baseOut + burnedFrax;
        fyFraxStored = stored;
        emit LiquidityRemoved(fraxReceived, poolAmount);
    }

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

    function execute(address to, uint256 value, bytes calldata data)
        external
        onlyByOwnGov
        returns (bool, bytes memory)
    {
        (bool success, bytes memory result) = to.call{value: value}(data);
        return (success, result);
    }

    /// @dev Mints fyFrax to `receiver` against `fraxAmount` of collateral, first using
    ///      fyFrax already held by the AMO. Returns the amount of fyFrax newly minted.
    function _mintFyFrax(Series memory s, address receiver, uint128 fraxAmount)
        internal
        returns (uint128 fyFraxMinted)
    {
        uint128 held = s.fyToken.balanceOf(address(this)).u128();
        uint128 fromStock = _min(held, fraxAmount);
        if (fromStock > 0 && receiver != address(this)) {
            s.fyToken.transfer(receiver, fromStock);
        }

        fyFraxMinted = fraxAmount - fromStock;
        if (fyFraxMinted > 0) {
            FRAX.transfer(fraxJoin, fyFraxMinted);
            ladle.pour(s.vaultId, receiver, fyFraxMinted.i128(), fyFraxMinted.i128());
        }
    }

    /// @dev Before maturity, repays debt with fyFrax and withdraws matching collateral to
    ///      `receiver`; surplus fyFrax is kept. At/after maturity, fyFrax is redeemed.
    function _burnFyFrax(Series memory s, address receiver, uint128 fyFraxAmount)
        internal
        returns (uint256 fraxAmount, uint128 fyFraxStored)
    {
        if (block.timestamp < s.maturity) {
            uint128 art = cauldron.balances(s.vaultId).art;
            uint128 burnAmount = _min(fyFraxAmount, art);
            if (burnAmount > 0) {
                s.fyToken.transfer(address(s.fyToken), burnAmount);
                ladle.pour(s.vaultId, receiver, -(burnAmount.i128()), -(burnAmount.i128()));
            }
            fraxAmount = burnAmount;
            fyFraxStored = fyFraxAmount - burnAmount;
        } else {
            fraxAmount = s.fyToken.redeem(receiver, fyFraxAmount);
            fyFraxStored = 0;
        }
    }
}
