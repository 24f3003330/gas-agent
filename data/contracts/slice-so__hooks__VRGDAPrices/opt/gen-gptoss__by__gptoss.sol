pragma solidity >=0.8.0;

import { wadExp, wadMul, unsafeWadMul, toWadUnsafe } from "../utils/SignedWadMath.sol";
import { ISliceProductPrice } from "../Slice/interfaces/utils/ISliceProductPrice.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";

abstract contract VRGDAPrices is ISliceProductPrice {
    address internal immutable _productsModuleAddress;

    constructor(address productsModuleAddress) {
        _productsModuleAddress = productsModuleAddress;
    }

    modifier onlyProductOwner(uint256 slicerId, uint256 productId) {
        IProductsModule products = IProductsModule(_productsModuleAddress);
        if (!products.isProductOwner(slicerId, productId, msg.sender)) {
            revert("NOT_PRODUCT_OWNER");
        }
        _;
    }

    function getVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor
    ) public pure virtual returns (uint256) {
        // Calculate target sale time for the next unit (sold + 1)
        int256 nextSoldWad = toWadUnsafe(sold + 1);
        int256 targetSaleTime = getTargetSaleTime(nextSoldWad, timeFactor);

        int256 timeDiff;
        unchecked {
            timeDiff = timeSinceStart - targetSaleTime;
        }

        int256 exponent = unsafeWadMul(decayConstant, timeDiff);
        int256 expResult = wadExp(exponent);
        int256 price = wadMul(targetPrice, expResult);
        return uint256(price);
    }

    function getTargetSaleTime(
        int256 sold,
        int256 timeFactor
    ) public view virtual returns (int256);

    function getAdjustedVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor,
        uint256 quantity
    ) public pure virtual returns (uint256 price) {
        uint256 total = 0;
        for (uint256 i = 0; i < quantity; ++i) {
            unchecked {
                total += getVRGDAPrice(
                    targetPrice,
                    decayConstant,
                    timeSinceStart,
                    sold + i,
                    timeFactor
                );
            }
        }
        return total;
    }

    function productPrice(
        uint256 slicerId,
        uint256 productId,
        address currency,
        uint256 quantity,
        address buyer,
        bytes memory data
    ) public view virtual override returns (uint256 ethPrice, uint256 currencyPrice);
}
