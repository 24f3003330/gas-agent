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
        if (targetPrices.length != currencies.length) {
            revert("INVALID_INPUTS");
        }

        int256 decayConstant = wadLn(1e18 - priceDecayPercent);
        if (decayConstant >= 0) {
            revert("NON_NEGATIVE_DECAY_CONSTANT");
        }

        (uint256 startUnits, bool infinite) = IProductsModule(productsModuleAddress).availableUnits(slicerId, productId);
        if (infinite) {
            revert("NON_FINITE_AVAILABILITY");
        }

        LogisticProductParams storage params = _productParams[slicerId][productId];
        params.startTime = block.timestamp;
        params.startUnits = startUnits;
        params.decayConstant = decayConstant;

        for (uint256 i = 0; i < currencies.length; i++) {
            params.pricingParams[currencies[i]] = LogisticVRGDAParams({
                targetPrice: targetPrices[i],
                timeScale: timeScale
            });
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
            int256 saleFactor = unsafeWadDiv(logisticLimit, toWadUnsafe(sold + 1)) - 1e18;
            int256 targetSaleTime = getTargetSaleTime(saleFactor, timeFactor);
            int256 exponent = unsafeWadMul(decayConstant, timeSinceStart - targetSaleTime);
            return uint256(wadMul(targetPrice, wadExp(exponent)));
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
            for (uint256 i = 0; i < quantity; i++) {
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
        return -unsafeWadDiv(wadLn(saleFactor), timeFactor);
    }

    function productPrice(
        uint256 slicerId,
        uint256 productId,
        address currency,
        uint256 quantity,
        address,
        bytes memory
    ) public view override returns (uint256 ethPrice, uint256 currencyPrice) {
        LogisticProductParams memory params = _productParams[slicerId][productId];
        if (params.startTime == 0) {
            revert("PRODUCT_UNSET");
        }

        LogisticVRGDAParams memory pricingParams = params.pricingParams[currency];

        (uint256 availableUnits, ) = IProductsModule(productsModuleAddress).availableUnits(slicerId, productId);
        uint256 sold = params.startUnits > availableUnits ? params.startUnits - availableUnits : 0;

        int256 timeSinceStart = toDaysWadUnsafe(block.timestamp - params.startTime);
        int256 logisticLimit = toWadUnsafe(params.startUnits + 1);

        uint256 calculatedPrice = getAdjustedVRGDALogisticPrice(
            pricingParams.targetPrice,
            params.decayConstant,
            timeSinceStart,
            logisticLimit,
            sold,
            pricingParams.timeScale,
            quantity
        );

        if (currency == address(0)) {
            ethPrice = calculatedPrice;
            currencyPrice = 0;
        } else {
            ethPrice = 0;
            currencyPrice = calculatedPrice;
        }
    }
}
