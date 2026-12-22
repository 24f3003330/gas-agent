pragma solidity >=0.8.0;

import { wadMul, toWadUnsafe, wadLn, unsafeWadDiv, toDaysWadUnsafe, unsafeDiv, wadExp, unsafeWadMul } from "../utils/SignedWadMath.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";
import { LogisticProductParams } from "./structs/LogisticProductParams.sol";
import { LogisticVRGDAParams } from "./structs/LogisticVRGDAParams.sol";
import { VRGDAPrices } from "./VRGDAPrices.sol";

contract LogisticVRGDAPrices is VRGDAPrices {
    constructor(address productsModuleAddress) VRGDAPrices(productsModuleAddress) {}

    function setProductPrice(
        uint256 slicerId,
        uint256 productId,
        address[] memory currencies,
        int256[] memory targetPrices,
        int256 priceDecayPercent,
        int256 timeScale
    ) external onlyProductOwner(slicerId, productId) {
        require(targetPrices.length == currencies.length, "INVALID_INPUTS");

        int256 decayConstant = wadLn(1e18 - priceDecayPercent);
        require(decayConstant < 0, "NON_NEGATIVE_DECAY_CONSTANT");

        (uint256 availableUnits_, bool isInfinite) =
            IProductsModule(_productsModuleAddress).availableUnits(slicerId, productId);
        require(!isInfinite, "NON_FINITE_AVAILABILITY");

        LogisticProductParams storage productParams = _productParams[slicerId][productId];
        productParams.startTime = block.timestamp;
        productParams.startUnits = availableUnits_;
        productParams.decayConstant = decayConstant;

        for (uint256 i = 0; i < currencies.length; i++) {
            productParams.pricingParams[currencies[i]] =
                LogisticVRGDAParams({targetPrice: targetPrices[i], timeScale: timeScale});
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
        int256 saleFactor = unsafeWadDiv(
            int256(sold + 1) * 1e18,
            logisticLimitDouble - int256(sold + 1) * 1e18
        );
        int256 targetSaleTime = getTargetSaleTime(saleFactor, timeFactor);
        int256 exponent = wadMul(decayConstant, timeSinceStart - targetSaleTime);
        return uint256(wadMul(targetPrice, wadExp(exponent)));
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
        for (uint256 i = 0; i < quantity; i++) {
            price += getVRGDALogisticPrice(
                targetPrice,
                decayConstant,
                timeSinceStart,
                logisticLimit,
                logisticLimit * 2,
                sold + i,
                timeFactor
            );
        }
    }

    function getTargetSaleTime(int256 saleFactor, int256 timeFactor)
        public
        pure
        override
        returns (int256)
    {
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
        require(productParams.startTime != 0, "PRODUCT_UNSET");

        LogisticVRGDAParams storage pricingParams = productParams.pricingParams[currency];
        (uint256 availableUnits_,) =
            IProductsModule(_productsModuleAddress).availableUnits(slicerId, productId);

        uint256 sold = productParams.startUnits - availableUnits_;
        int256 timeSinceStart =
            toDaysWadUnsafe(block.timestamp - productParams.startTime);
        int256 logisticLimit = toWadUnsafe(productParams.startUnits + 1);

        uint256 price = getAdjustedVRGDALogisticPrice(
            pricingParams.targetPrice,
            productParams.decayConstant,
            timeSinceStart,
            logisticLimit,
            sold,
            pricingParams.timeScale,
            quantity
        );

        if (currency == address(0)) {
            ethPrice = price;
        } else {
            currencyPrice = price;
        }
    }
}
