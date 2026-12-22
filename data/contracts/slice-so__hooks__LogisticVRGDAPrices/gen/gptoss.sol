pragma solidity >=0.8.0;

import { wadMul, toWadUnsafe, wadLn, unsafeWadDiv, toDaysWadUnsafe, unsafeDiv, wadExp, unsafeWadMul } from "../utils/SignedWadMath.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";
import { LogisticProductParams } from "./structs/LogisticProductParams.sol";
import { LogisticVRGDAParams } from "./structs/LogisticVRGDAParams.sol";
import { VRGDAPrices } from "./VRGDAPrices.sol";

contract LogisticVRGDAPrices is VRGDAPrices {
    // Nested mapping: slicerId => productId => LogisticProductParams
    mapping(uint256 => mapping(uint256 => LogisticProductParams)) private _productParams;

    constructor(address productsModuleAddress) VRGDAPrices(productsModuleAddress) {}

    /**
     * @notice Set pricing parameters for a product.
     */
    function setProductPrice(
        uint256 slicerId,
        uint256 productId,
        address[] memory currencies,
        int256[] memory targetPrices,
        int256 priceDecayPercent,
        int256 timeScale
    ) external onlyProductOwner(slicerId, productId) {
        require(currencies.length == targetPrices.length, "INVALID_INPUTS");

        // Compute decay constant: ln(1e18 - priceDecayPercent)
        int256 one = toWadUnsafe(1e18);
        int256 decayConstant = wadLn(one - priceDecayPercent);
        require(decayConstant < 0, "NON_NEGATIVE_DECAY_CONSTANT");

        // Get current availability
        (uint256 availableUnits, bool infinite) = IProductsModule(_productsModuleAddress).availableUnits(
            slicerId,
            productId
        );
        require(!infinite, "NON_FINITE_AVAILABILITY");

        // Store base parameters
        LogisticProductParams storage prodParams = _productParams[slicerId][productId];
        prodParams.startTime = block.timestamp;
        prodParams.startUnits = availableUnits;
        prodParams.decayConstant = decayConstant;

        // Store per‑currency VRGDA parameters
        for (uint256 i = 0; i < currencies.length; ++i) {
            prodParams.pricingParams[currencies[i]] = LogisticVRGDAParams({
                targetPrice: targetPrices[i],
                timeScale: timeScale
            });
        }
    }

    /**
     * @notice Compute the price for a single unit using the logistic VRGDA formula.
     */
    function getVRGDALogisticPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        int256 logisticLimit,
        int256 logisticLimitDouble,
        uint256 sold,
        int256 timeFactor
    ) public pure returns (uint256) {
        // saleFactor = (sold + 1) * logisticLimitDouble / logisticLimit
        int256 saleFactor = unsafeWadDiv(
            (int256(sold) + 1) * logisticLimitDouble,
            logisticLimit
        );

        int256 targetSaleTime = getTargetSaleTime(saleFactor, timeFactor);
        int256 exponent = wadMul(decayConstant, timeSinceStart - targetSaleTime);
        int256 price = wadMul(targetPrice, wadExp(exponent));
        return uint256(price);
    }

    /**
     * @notice Compute the total price for `quantity` units.
     */
    function getAdjustedVRGDALogisticPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        int256 logisticLimit,
        uint256 sold,
        int256 timeFactor,
        uint256 quantity
    ) public pure returns (uint256 price) {
        price = 0;
        for (uint256 i = 0; i < quantity; ++i) {
            price += getVRGDALogisticPrice(
                targetPrice,
                decayConstant,
                timeSinceStart,
                logisticLimit,
                unsafeWadMul(logisticLimit, toWadUnsafe(2)), // logisticLimitDouble
                sold + i,
                timeFactor
            );
        }
    }

    /**
     * @notice Compute the target sale time for a given sale factor.
     * @dev Overrides the abstract definition in VRGDAPrices.
     */
    function getTargetSaleTime(int256 saleFactor, int256 timeFactor)
        public
        pure
        override
        returns (int256)
    {
        // ln(saleFactor - 1e18) / timeFactor, then negate
        int256 ln = wadLn(saleFactor - toWadUnsafe(1e18));
        int256 result = unsafeWadDiv(ln, timeFactor);
        return -result;
    }

    /**
     * @notice View function returning the price in ETH and/or a chosen currency.
     */
    function productPrice(
        uint256 slicerId,
        uint256 productId,
        address currency,
        uint256 quantity,
        address,
        bytes memory
    ) public view override returns (uint256 ethPrice, uint256 currencyPrice) {
        LogisticProductParams storage prodParams = _productParams[slicerId][productId];
        require(prodParams.startTime != 0, "PRODUCT_UNSET");

        LogisticVRGDAParams storage vrgdaParams = prodParams.pricingParams[currency];
        require(vrgdaParams.timeScale != 0 || vrgdaParams.targetPrice != 0, "PRODUCT_UNSET");

        // Current availability
        (uint256 availableUnits, ) = IProductsModule(_productsModuleAddress).availableUnits(
            slicerId,
            productId
        );

        uint256 sold = prodParams.startUnits - availableUnits;

        // Time since start in days, scaled to wad
        int256 timeSinceStart = toDaysWadUnsafe(block.timestamp - prodParams.startTime);

        // Logistic limits (scaled)
        int256 logisticLimit = toWadUnsafe(prodParams.startUnits + 1);
        int256 logisticLimitDouble = unsafeWadMul(logisticLimit, toWadUnsafe(2));

        if (currency == address(0)) {
            ethPrice = getAdjustedVRGDALogisticPrice(
                vrgdaParams.targetPrice,
                prodParams.decayConstant,
                timeSinceStart,
                logisticLimit,
                sold,
                vrgdaParams.timeScale,
                quantity
            );
            currencyPrice = 0;
        } else {
            currencyPrice = getAdjustedVRGDALogisticPrice(
                vrgdaParams.targetPrice,
                prodParams.decayConstant,
                timeSinceStart,
                logisticLimit,
                sold,
                vrgdaParams.timeScale,
                quantity
            );
            ethPrice = 0;
        }
    }
}
