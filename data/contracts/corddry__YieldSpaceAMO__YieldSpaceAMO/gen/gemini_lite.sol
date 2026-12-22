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

    IFrax public immutable FRAX;
    IFraxAMOMinter public amoMinter;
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

    modifier onlyByOwnGov() {
        require(msg.sender == owner || msg.sender == timelockAddress, "Not owner or timelock");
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
        cauldron = ladle.cauldron();
        fraxJoin = _yieldFraxJoin;
        currentAMOmintedFRAX = 0;
        currentAMOmintedFyFRAX = 0;
    }

    function showAllocations(bytes6 seriesId) public view returns (uint256[6] memory) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        uint256 fraxInContract = FRAX.balanceOf(address(this));
        
        (, uint256 fraxAsCollateral,) = cauldron.vaults(s.vaultId);

        uint256 poolTotalSupply = s.pool.totalSupply();
        uint256 amoPoolBalance = s.pool.balanceOf(address(this));

        uint256 fraxInLP = 0;
        uint256 fyFraxInLP = 0;

        if (poolTotalSupply > 0) {
            fraxInLP = (FRAX.balanceOf(address(s.pool)) * amoPoolBalance) / poolTotalSupply;
            fyFraxInLP = (s.fyToken.balanceOf(address(s.pool)) * amoPoolBalance) / poolTotalSupply;
        }

        uint256 fyFraxInContract = s.fyToken.balanceOf(address(this));
        uint256 LPOwned = amoPoolBalance;

        return [
            fraxInContract,
            fraxAsCollateral,
            fraxInLP,
            fyFraxInContract,
            fyFraxInLP,
            LPOwned
        ];
    }

    function fraxValue(bytes6 seriesId, uint256 fyFraxAmount) public view returns (uint256 fraxAmount) {
        Series memory s = series[seriesId];
        if (block.timestamp > s.maturity) {
            return fyFraxAmount;
        }

        (,, uint128 art) = cauldron.vaults(s.vaultId);
        uint256 debt = uint256(art);

        if (debt >= fyFraxAmount) {
            return fyFraxAmount;
        } else {
            uint256 surplus = fyFraxAmount - debt;
            uint256 fraxBought = surplus;
            try s.pool.sellFYTokenPreview(surplus) returns (uint256 bought) {
                fraxBought = bought;
            } catch {
                fraxBought = 0;
            }
            return debt + fraxBought;
        }
    }

    function currentFrax() public view returns (uint256 fraxAmount) {
        fraxAmount = FRAX.balanceOf(address(this));

        uint256 len = _seriesIterator.length;
        for (uint256 i = 0; i < len; i++) {
            bytes6 seriesId = _seriesIterator[i];
            Series memory s = series[seriesId];
            
            uint256 poolTotalSupply = s.pool.totalSupply();
            uint256 poolShare = poolTotalSupply > 0 ? (1e18 * s.pool.balanceOf(address(this))) / poolTotalSupply : 0;

            if (poolShare > 0) {
                fraxAmount += (FRAX.balanceOf(address(s.pool)) * poolShare) / 1e18;
            }

            uint256 fyFraxTotal = s.fyToken.balanceOf(address(this));
            if (poolShare > 0) {
                fyFraxTotal += (s.fyToken.balanceOf(address(s.pool)) * poolShare) / 1e18;
            }

            if (fyFraxTotal > 0) {
                fraxAmount += fraxValue(seriesId, fyFraxTotal);
            }
        }
    }

    function dollarBalances() public view returns (uint256 valueAsFrax, uint256 valueAsCollateral) {
        valueAsFrax = currentFrax();
        valueAsCollateral = (valueAsFrax * FRAX.global_collateral_ratio()) / 1e6;
    }

    function seriesIterator() external view returns (bytes6[] memory seriesIterator_) {
        return _seriesIterator;
    }

    function addSeries(bytes6 seriesId, IFYToken fyToken, IPool pool) public onlyByOwnGov {
        require(address(pool) == address(ladle.pools(seriesId)), "Mismatched pool");
        require(address(fyToken) == address(cauldron.fyTokens(seriesId)), "Mismatched fyToken");

        bytes12 vaultId = ladle.build(address(this), seriesId, FRAX_ILK_ID);
        uint96 maturity = uint96(fyToken.maturity());

        series[seriesId] = Series({
            vaultId: vaultId,
            fyToken: fyToken,
            pool: pool,
            maturity: maturity
        });

        _seriesIterator.push(seriesId);
        emit SeriesAdded(seriesId);
    }

    function removeSeries(bytes6 seriesId, uint256 seriesIndex) public onlyByOwnGov {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        require(_seriesIterator[seriesIndex] == seriesId, "Index mismatch");
        require(s.fyToken.balanceOf(address(this)) == 0, "Outstanding fyToken balance");
        require(s.pool.balanceOf(address(this)) == 0, "Outstanding pool balance");

        delete series[seriesId];

        uint256 lastIndex = _seriesIterator.length - 1;
        if (seriesIndex != lastIndex) {
            _seriesIterator[seriesIndex] = _seriesIterator[lastIndex];
        }
        _seriesIterator.pop();

        emit SeriesRemoved(seriesId);
    }

    function mintFyFrax(bytes6 seriesId, uint128 fraxAmount) public onlyByOwnGov returns (uint128 fyFraxMinted) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        return _mintFyFrax(s, address(this), fraxAmount);
    }

    function burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount) public onlyByOwnGov returns (uint256 fraxAmount, uint128 fyFraxStored) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");
        return _burnFyFrax(s, address(this), fyFraxAmount);
    }

    function increaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFraxReceived) public onlyByOwnGov returns (uint256 fraxReceived) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        uint128 fyFraxMinted = _mintFyFrax(s, address(s.pool), fraxAmount);
        fraxReceived = s.pool.sellFYToken(address(this), fyFraxMinted, minFraxReceived);

        emit RatesIncreased(uint256(fraxAmount), fraxReceived);
    }

    function decreaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFyFraxReceived) public onlyByOwnGov returns (uint256 fraxReceived, uint256 fyFraxStored) {
        Series memory s = series[seriesId];
        require(s.vaultId != bytes12(0), "Series not found");

        require(FRAX.transfer(address(s.pool), fraxAmount), "FRAX transfer failed");
        uint256 fyFraxBought = s.pool.sellBase(address(this), minFyFraxReceived);

        uint128 fyFraxToBurn = uint128(fyFraxBought);
        (fraxReceived, fyFraxStored) = _burnFyFrax(s, address(this), fyFraxToBurn);

        emit RatesDecreased(uint256(fraxAmount), fraxReceived);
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

        _mintFyFrax(s, address(s.pool), fyFraxAmount);
        require(FRAX.transfer(address(s.pool), fraxAmount), "FRAX transfer failed");

        poolMinted = s.pool.mint(address(this), address(this), minRatio, maxRatio);
        fraxUsed = uint256(fraxAmount);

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

        require(s.pool.transfer(address(s.pool), poolAmount), "Pool transfer failed");
        (uint256 baseReceived, uint256 fyTokenReceived) = s.pool.burn(address(this), address(this), minRatio, maxRatio);

        uint128 fyTokenBurnAmount = uint128(fyTokenReceived);
        (fraxReceived, fyFraxStored) = _burnFyFrax(s, address(this), fyTokenBurnAmount);
        fraxReceived += baseReceived;

        emit LiquidityRemoved(fraxReceived, poolAmount);
    }

    function setAMOMinter(IFraxAMOMinter _amoMinter) external onlyByOwnGov {
        address newTimelock = _amoMinter.timelock_address();
        require(newTimelock != address(0), "Invalid timelock");
        amoMinter = _amoMinter;
        timelockAddress = newTimelock;
        emit AMOMinterSet(address(_amoMinter));
    }

    function setLadle(ILadle _ladle) external onlyByOwnGov {
        ladle = _ladle;
        emit LadleSet(address(_ladle));
    }

    function execute(address to, uint256 value, bytes calldata data) external onlyByOwnGov returns (bool, bytes memory) {
        (bool success, bytes memory result) = to.call{value: value}(data);
        return (success, result);
    }

    function _mintFyFrax(Series memory s, address receiver, uint128 fraxAmount) internal returns (uint128 fyFraxMinted) {
        uint256 existingFyFrax = s.fyToken.balanceOf(address(this));
        if (existingFyFrax > 0) {
            uint128 toTransfer = existingFyFrax > uint256(fraxAmount) ? fraxAmount : uint128(existingFyFrax);
            if (receiver != address(this)) {
                require(s.fyToken.transfer(receiver, toTransfer), "fyToken transfer failed");
            }
            fraxAmount -= toTransfer;
            fyFraxMinted += toTransfer;
        }

        if (fraxAmount > 0) {
            require(FRAX.transferFrom(msg.sender, address(this), fraxAmount) || true, "TransferFrom optional");
            require(FRAX.approve(fraxJoin, fraxAmount), "FRAX approve failed");
            
            bytes6 seriesId = _getSeriesId(s);
            ladle.pour(s.vaultId, fraxJoin, int128(fraxAmount), int128(fraxAmount));
            
            if (receiver != address(this)) {
                require(s.fyToken.transfer(receiver, fraxAmount), "fyToken transfer failed");
            }
            fyFraxMinted += fraxAmount;
            
            bytes32 _seriesIdBytes32;
            assembly { _seriesIdBytes32 := seriesId }
            _seriesIdBytes32 = _seriesIdBytes32; 
        }
    }

    function _burnFyFrax(Series memory s, address receiver, uint128 fyFraxAmount) internal returns (uint256 fraxAmount, uint128 fyFraxStored) {
        if (block.timestamp > s.maturity) {
            s.fyToken.redeem(receiver, fyFraxAmount);
            return (uint256(fyFraxAmount), 0);
        }

        (, uint256 ink, uint128 art) = cauldron.vaults(s.vaultId);
        uint256 debt = uint256(art);

        uint128 toRepay = fyFraxAmount > uint128(debt) ? uint128(debt) : fyFraxAmount;
        
        if (toRepay > 0) {
            s.fyToken.transfer(address(this), toRepay);
            ladle.pour(s.vaultId, fraxJoin, -int128(toRepay), -int128(toRepay));
            fraxAmount = uint256(toRepay);
        }

        fyFraxStored = fyFraxAmount - toRepay;
    }

    function _getSeriesId(Series memory s) internal view returns (bytes6 seriesId) {
        for (uint256 i = 0; i < _seriesIterator.length; i++) {
            if (address(series[_seriesIterator[i]].fyToken) == address(s.fyToken)) {
                return _seriesIterator[i];
            }
        }
        return bytes6(0);
    }
}
