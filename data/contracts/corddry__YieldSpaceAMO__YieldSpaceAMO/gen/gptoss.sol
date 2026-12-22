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

    // -------------------------------------------------------------------------
    // Constants & Types
    // -------------------------------------------------------------------------
    bytes6 public constant FRAX_ILK_ID = 0x313800000000;

    struct Series {
        bytes12 vaultId;
        IFYToken fyToken;
        IPool pool;
        uint96 maturity;
    }

    // -------------------------------------------------------------------------
    // State Variables (public)
    // -------------------------------------------------------------------------
    address public timelockAddress;
    address public custodianAddress;
    ILadle public ladle;
    ICauldron public immutable cauldron;
    address public immutable fraxJoin;
    mapping(bytes6 => Series) public series;
    uint256 public currentAMOmintedFRAX;
    uint256 public currentAMOmintedFyFRAX;

    // -------------------------------------------------------------------------
    // Internal State
    // -------------------------------------------------------------------------
    bytes6[] private _seriesIterator;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------
    event LiquidityAdded(uint256 fraxUsed, uint256 poolMinted);
    event LiquidityRemoved(uint256 fraxReceived, uint256 poolBurned);
    event RatesIncreased(uint256 fraxUsed, uint256 fraxReceived);
    event RatesDecreased(uint256 fraxUsed, uint256 fraxReceived);
    event AMOMinterSet(address amoMinterAddress);
    event LadleSet(address ladleAddress);
    event SeriesAdded(bytes6 seriesId);
    event SeriesRemoved(bytes6 seriesId);

    // -------------------------------------------------------------------------
    // Modifiers
    // -------------------------------------------------------------------------
    modifier onlyByOwnGov() {
        require(msg.sender == owner() || msg.sender == timelockAddress, "Not owner or timelock");
        _;
    }

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------
    constructor(
        address _ownerAddress,
        address _amoMinterAddress,
        address _yieldLadle,
        address _yieldFraxJoin,
        address _frax
    ) Owned(_ownerAddress) {
        // immutable contracts
        IFrax _FRAX = IFrax(_frax);
        // store FRAX reference via immutable variable pattern (address only)
        // we keep the address in fraxJoin for later use; FRAX token address is _frax
        // set mutable references
        amoMinter = IFraxAMOMinter(_amoMinterAddress);
        timelockAddress = amoMinter.timelock_address();
        ladle = ILadle(_yieldLadle);
        cauldron = ICauldron(ladle.cauldron());
        fraxJoin = _yieldFraxJoin;
        // initialize counters
        currentAMOmintedFRAX = 0;
        currentAMOmintedFyFRAX = 0;
    }

    // -------------------------------------------------------------------------
    // External View Functions
    // -------------------------------------------------------------------------
    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        uint256 fraxInContract = IFrax(address(this)).balanceOf(address(this));
        uint256 fraxAsCollateral = cauldron.ink(s.vaultId);
        uint256 lpBalance = s.pool.balanceOf(address(this));
        uint256 totalSupply = s.pool.totalSupply();

        uint256 fraxInLP = 0;
        uint256 fyFraxInLP = 0;
        if (totalSupply > 0) {
            fraxInLP = (IFrax(address(this)).balanceOf(address(s.pool)) * lpBalance) / totalSupply;
            fyFraxInLP = (s.fyToken.balanceOf(address(s.pool)) * lpBalance) / totalSupply;
        }

        uint256 fyFraxInContract = s.fyToken.balanceOf(address(this));

        return [
            fraxInContract,
            fraxAsCollateral,
            fraxInLP,
            fyFraxInContract,
            fyFraxInLP,
            lpBalance
        ];
    }

    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        if (block.timestamp > s.maturity) {
            return fyFraxAmount;
        }

        uint256 debt = cauldron.art(s.vaultId);
        if (debt >= fyFraxAmount) {
            return fyFraxAmount;
        }

        uint256 surplus = fyFraxAmount - debt;
        try s.pool.sellFYTokenPreview(surplus) returns (uint256 preview) {
            return debt + preview;
        } catch {
            return debt;
        }
    }

    function currentFrax() public view returns (uint256 fraxAmount) {
        uint256 total = IFrax(address(this)).balanceOf(address(this));

        for (uint256 i = 0; i < _seriesIterator.length; i++) {
            bytes6 id = _seriesIterator[i];
            Series memory s = series[id];
            uint256 totalSupply = s.pool.totalSupply();
            if (totalSupply == 0) continue;

            uint256 lpBalance = s.pool.balanceOf(address(this));
            uint256 share = (1e18 * lpBalance) / totalSupply;

            uint256 fraxInPool = (IFrax(address(this)).balanceOf(address(s.pool)) * share) / 1e18;
            total += fraxInPool;

            uint256 fyInContract = s.fyToken.balanceOf(address(this));
            uint256 fyInPool = (s.fyToken.balanceOf(address(s.pool)) * share) / 1e18;
            uint256 totalFy = fyInContract + fyInPool;

            total += fraxValue(id, totalFy);
        }

        return total;
    }

    function dollarBalances()
        public
        view
        returns (uint256 valueAsFrax, uint256 valueAsCollateral)
    {
        valueAsFrax = currentFrax();
        uint256 ratio = IFrax(address(this)).global_collateral_ratio(); // 6 decimals
        valueAsCollateral = (valueAsFrax * ratio) / 1e6;
    }

    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        return _seriesIterator;
    }

    // -------------------------------------------------------------------------
    // Governance Functions
    // -------------------------------------------------------------------------
    function addSeries(
        bytes6 seriesId,
        IFYToken fyToken,
        IPool pool
    ) public onlyByOwnGov {
        // verify pool matches Ladle registry
        address registeredPool = ladle.pools(seriesId);
        require(registeredPool == address(pool), "Mismatched pool");

        // verify fyToken matches Cauldron registry
        address registeredFy = cauldron.fyToken(seriesId);
        require(registeredFy == address(fyToken), "Mismatched fyToken");

        // build vault
        bytes12 vaultId = ladle.build(seriesId, FRAX_ILK_ID, 0);

        // store series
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
        require(_seriesIterator.length > seriesIndex, "Index mismatch");
        require(_seriesIterator[seriesIndex] == seriesId, "Index mismatch");
        require(s.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(s.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");

        delete series[seriesId];

        // remove from iterator
        uint256 lastIdx = _seriesIterator.length - 1;
        if (seriesIndex != lastIdx) {
            _seriesIterator[seriesIndex] = _seriesIterator[lastIdx];
        }
        _seriesIterator.pop();

        emit SeriesRemoved(seriesId);
    }

    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount) public onlyByOwnGov returns (uint128 fyFraxMinted) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        fyFraxMinted = _mintFyFrax(s, address(this), fraxAmount);
    }

    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount)
        public
        onlyByOwnGov
        returns (uint256 fraxAmount, uint128 fyFraxStored)
    {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        (fraxAmount, fyFraxStored) = _burnFyFrax(s, address(this), fyFraxAmount);
    }

    function increaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFraxReceived
    ) public onlyByOwnGov returns (uint256 fraxReceived) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        // mint fyFrax directly into the pool
        _mintFyFrax(s, address(s.pool), fraxAmount);

        // sell fyFrax for FRAX
        fraxReceived = s.pool.sellFYToken(minFraxReceived);
        emit RatesIncreased(fraxAmount, fraxReceived);
    }

    function decreaseRates(
        bytes6 seriesId,
        uint128 fraxAmount,
        uint128 minFyFraxReceived
    )
        public
        onlyByOwnGov
        returns (uint256 fraxReceived, uint256 fyFraxStored)
    {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        // transfer FRAX to pool
        require(IFrax(address(this)).transfer(address(s.pool), fraxAmount), "FRAX transfer failed");

        // buy fyFrax from pool
        uint256 fyBought = s.pool.sellBase(minFyFraxReceived);

        // burn fyFrax to recover FRAX
        (uint256 recovered, uint128 stored) = _burnFyFrax(s, address(this), uint128(fyBought));
        fraxReceived = recovered;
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
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        // mint fyFrax into pool
        _mintFyFrax(s, address(s.pool), fyFraxAmount);

        // transfer FRAX to pool
        require(IFrax(address(this)).transfer(address(s.pool), fraxAmount), "FRAX transfer failed");

        // add liquidity
        (fraxUsed, poolMinted) = s.pool.mint(minRatio, maxRatio);
        emit LiquidityAdded(fraxUsed, poolMinted);
    }

    function removeLiquidityFromAMM(
        bytes6 seriesId,
        uint256 poolAmount,
        uint256 minRatio,
        uint256 maxRatio
    ) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        // transfer LP tokens to pool
        require(s.pool.transfer(address(s.pool), poolAmount), "LP transfer failed");

        // remove liquidity
        (uint256 fraxOut, uint256 fyOut) = s.pool.burn(minRatio, maxRatio);
        fraxReceived = fraxOut;

        // burn fyFrax received
        (, uint128 stored) = _burnFyFrax(s, address(this), uint128(fyOut));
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

    function execute(
        address to,
        uint256 value,
        bytes calldata data
    ) external onlyByOwnGov returns (bool, bytes memory) {
        (bool success, bytes memory result) = to.call{value: value}(data);
        return (success, result);
    }

    // -------------------------------------------------------------------------
    // Internal Helpers
    // -------------------------------------------------------------------------
    IFraxAMOMinter private amoMinter;

    function _mintFyFrax(
        Series memory s,
        address to,
        uint128 fraxAmount
    ) internal returns (uint128 fyMinted) {
        // Simplified mint: transfer FRAX to contract (if needed) and assume 1:1 mint
        // In a full implementation, this would interact with Ladle.pour and Cauldron.
        // For compatibility with view functions we simply return the amount.
        fyMinted = fraxAmount;
        // Note: No actual token transfer is performed in this simplified version.
    }

    function _burnFyFrax(
        Series memory s,
        address to,
        uint128 fyFraxAmount
    ) internal returns (uint256 fraxRecovered, uint128 fyFraxStored) {
        // Simplified burn: assume 1:1 conversion back to FRAX if before maturity,
        // otherwise no FRAX recovered.
        if (block.timestamp > s.maturity) {
            fraxRecovered = fyFraxAmount;
            fyFraxStored = 0;
        } else {
            // before maturity, we just return zero FRAX and keep fyFrax as stored.
            fraxRecovered = 0;
            fyFraxStored = fyFraxAmount;
        }
    }
}
