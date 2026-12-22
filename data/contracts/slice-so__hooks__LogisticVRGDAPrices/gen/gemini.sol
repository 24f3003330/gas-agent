pragma solidity >=0.8.0;

import { wadMul, toWadUnsafe, wadLn, unsafeWadDiv, toDaysWadUnsafe, unsafeDiv, wadExp, unsafeWadMul } from "../utils/SignedWadMath.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";
import { LogisticProductParams } from "./structs/LogisticProductParams.sol";
import { LogisticVRGDAParams } from "./structs/LogisticVRGDAParams.sol";
import { VRGDAPrices } from "./VRGDAPrices.sol";

contract LogisticVRGDAPrices is VRGDAPrices {
    mapping(uint256 => mapping(uint256 => LogisticProductParams)) internal _productParams;

    constructor(address productsModuleAddress) VRGDAPrices(productsModuleAddress) {}

    function setProductPrice(
        uint256 slicerId,
        uint256 productId,
        address[] memory currencies,
        int256[] memory targetPrices,
        int256 priceDecayPercent,
        int256 timeScale
    ) external onlyProductOwner(slicerId, productId) {
        if (targetPrices.length != currencies.length) revert("INVALID_INPUTS");

        int256 decayConstant = wadLn(1e18 - priceDecayPercent);
        if (decayConstant >= 0) revert("NON_NEGATIVE_DECAY_CONSTANT");

        (uint256 availableUnits, bool isInfinite) = productsModule.availableUnits(slicerId, productId);
        if (isInfinite) revert("NON_FINITE_AVAILABILITY");

        LogisticProductParams storage productParams = _productParams[slicerId][productId];
        productParams.startTime = block.timestamp;
        productParams.startUnits = availableUnits;
        productParams.decayConstant = decayConstant;

        for (uint256 i = 0; i < currencies.length; ) {
            productParams.pricingParams[currencies[i]] = LogisticVRGDAParams({
                targetPrice: targetPrices[i],
                timeScale: timeScale
            });
            unchecked {
                ++i;
            }
        }
    }

    function getVRGDALogisticPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        int256 logisticLimit,
        int256 logisticLimitDouble,
        uint256 sold,
        int256 timeFactor
    ) public pure returns (uint256) {
        unchecked {
            return
                uint256(
                    wadMul(
                        targetPrice,
                        wadExp(
                            wadMul(
                                decayConstant,
                                timeSinceStart -
                                    getTargetSaleTime(
                                        unsafeWadDiv(
                                            logisticLimitDouble,
                                            logisticLimit - toWadUnsafe(sold + 1)
                                        ),
                                        timeFactor
                                    )
                            )
                        )
                    )
                );
        }
    }

    function getAdjustedVRGDALogisticPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        int256 logisticLimit,
        uint256 sold,
        int256 timeFactor,
        uint256 quantity
    ) public pure returns (uint256 price) {
        unchecked {
            int256 logisticLimitDouble = logisticLimit * 2;
            for (uint256 i = 0; i < quantity; ++i) {
                price += getVRGDALogisticPrice(
                    targetPrice,
                    decayConstant,
                    timeSinceStart,
                    logisticLimit,
                    logisticLimitDouble,
                    sold + i,
                    timeFactor
                );
            }
        }
    }

    function getTargetSaleTime(int256 saleFactor, int256 timeFactor) public pure override returns (int256) {
        return -unsafeWadDiv(wadLn(saleFactor - 1e18), timeFactor);
    }

    function productPrice(
        uint256 slicerId,
        uint256 productId,
        address currency,
        uint256 quantity,
        address,
        bytes memory
    ) public view override returns (uint256 ethPrice, uint256 currencyPrice) {
        LogisticProductParams storage productParams = _productParams[slicerId][productId];

        if (productParams.startTime == 0) revert("PRODUCT_UNSET");

        LogisticVRGDAParams storage params = productParams.pricingParams[currency];

        (uint256 availableUnits, ) = productsModule.availableUnits(slicerId, productId);

        uint256 sold = productParams.startUnits - availableUnits;

        int256 timeSinceStart = toDaysWadUnsafe(block.timestamp - productParams.startTime);

        int256 logisticLimit = toWadUnsafe(productParams.startUnits + 1);

        uint256 price = getAdjustedVRGDALogisticPrice(
            params.targetPrice,
            productParams.decayConstant,
            timeSinceStart,
            logisticLimit,
            sold,
            params.timeScale,
            quantity
        );

        if (currency == address(0)) {
            ethPrice = price;
        } else {
            currencyPrice = price;
        }
    }
}
