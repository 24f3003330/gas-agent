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
        if (!IProductsModule(_productsModuleAddress).isProductOwner(slicerId, productId, msg.sender)) {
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
    ) public view virtual returns (uint256) {
        unchecked {
            return
                uint256(
                    wadMul(
                        targetPrice,
                        wadExp(
                            unsafeWadMul(
                                decayConstant,
                                timeSinceStart - getTargetSaleTime(toWadUnsafe(sold + 1), timeFactor)
                            )
                        )
                    )
                );
        }
    }

    function getTargetSaleTime(int256 sold, int256 timeFactor) public view virtual returns (int256);

    function getAdjustedVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor,
        uint256 quantity
    ) public view virtual returns (uint256 price) {
        for (uint256 i = 0; i < quantity; ) {
            price += getVRGDAPrice(
                targetPrice,
                decayConstant,
                timeSinceStart,
                sold + i,
                timeFactor
            );
            unchecked {
                ++i;
            }
        }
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
