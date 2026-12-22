pragma solidity >=0.8.0;

import { wadMul, toWadUnsafe, wadLn, unsafeWadDiv, toDaysWadUnsafe, unsafeDiv, wadExp, unsafeWadMul } from "../utils/SignedWadMath.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";
import { LogisticProductParams } from "./structs/LogisticProductParams.sol";
import { LogisticVRGDAParams } from "./structs/LogisticVRGDAParams.sol";
import { VRGDAPrices } from "./VRGDAPrices.sol";

/// @title Logistic Variable Rate Gradual Dutch Auction pricing for Slice products
/// @notice Prices products with a limited supply, targeting a logistic issuance curve.
contract LogisticVRGDAPrices is VRGDAPrices {
    /*//////////////////////////////////////////////////////////////
                                STORAGE
    //////////////////////////////////////////////////////////////*/

    /// @dev slicerId => productId => pricing parameters
    mapping(uint256 => mapping(uint256 => LogisticProductParams)) internal _productParams;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(address productsModuleAddress) VRGDAPrices(productsModuleAddress) {}

    /*//////////////////////////////////////////////////////////////
                               FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    /// @notice Set the logistic VRGDA parameters of a product.
    /// @param slicerId ID of the slicer
    /// @param productId ID of the product
    /// @param currencies Currencies in which the product can be purchased
    /// @param targetPrices Target price for each currency, scaled by 1e18
    /// @param priceDecayPercent Price decay per unit of time, scaled by 1e18
    /// @param timeScale Steepness of the logistic curve, scaled by 1e18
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
        // The decay constant must be negative for the VRGDA to work.
        require(decayConstant < 0, "NON_NEGATIVE_DECAY_CONSTANT");

        (uint256 availableUnits, bool isInfinite) =
            IProductsModule(_productsModuleAddress).availableUnits(slicerId, productId);
        require(!isInfinite, "NON_FINITE_AVAILABILITY");

        LogisticProductParams storage productParams = _productParams[slicerId][productId];
        productParams.startTime = uint40(block.timestamp);
        productParams.startUnits = uint32(availableUnits);
        productParams.decayConstant = int184(decayConstant);

        for (uint256 i; i < currencies.length; ) {
            productParams.pricingParams[currencies[i]] = LogisticVRGDAParams(
                int128(targetPrices[i]),
                int128(timeScale)
            );

            unchecked {
                ++i;
            }
        }
    }

    /// @notice Price of the unit following `sold` units, according to the logistic VRGDA.
    /// @param targetPrice Target price, scaled by 1e18
    /// @param decayConstant Natural log of (1 - price decay percent), scaled by 1e18
    /// @param timeSinceStart Days elapsed since start, scaled by 1e18
    /// @param logisticLimit Units to sell plus 1, scaled by 1e18
    /// @param logisticLimitDouble Twice `logisticLimit`, scaled by 1e18
    /// @param sold Units sold so far
    /// @param timeFactor Time scale of the logistic curve, scaled by 1e18
    /// @return Price of a single unit, scaled by 1e18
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
            int256 targetSaleTime = getTargetSaleTime(
                unsafeWadDiv(logisticLimitDouble, toWadUnsafe(sold + 1) + logisticLimit),
                timeFactor
            );

            return uint256(
                wadMul(targetPrice, wadExp(unsafeWadMul(decayConstant, timeSinceStart - targetSaleTime)))
            );
        }
    }

    /// @notice Total price of `quantity` units, starting after `sold` units.
    /// @param targetPrice Target price, scaled by 1e18
    /// @param decayConstant Natural log of (1 - price decay percent), scaled by 1e18
    /// @param timeSinceStart Days elapsed since start, scaled by 1e18
    /// @param logisticLimit Units to sell plus 1, scaled by 1e18
    /// @param sold Units sold so far
    /// @param timeFactor Time scale of the logistic curve, scaled by 1e18
    /// @param quantity Units being purchased
    /// @return price Total price, scaled by 1e18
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
            for (uint256 i; i < quantity; ++i) {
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
    }

    /// @notice Time, in days, by which a given sale should happen to be on pace.
    /// @param saleFactor Sales-dependent factor, scaled by 1e18
    /// @param timeFactor Time-dependent factor, scaled by 1e18
    /// @return Target sale time, scaled by 1e18
    function getTargetSaleTime(int256 saleFactor, int256 timeFactor) public pure override returns (int256) {
        unchecked {
            return -unsafeWadDiv(wadLn(saleFactor - 1e18), timeFactor);
        }
    }

    /// @notice Price of `quantity` units of a product in the chosen currency.
    /// @param slicerId ID of the slicer
    /// @param productId ID of the product
    /// @param currency Currency used for the purchase, `address(0)` for ETH
    /// @param quantity Units being purchased
    /// @return ethPrice Total price in ETH, if `currency` is `address(0)`
    /// @return currencyPrice Total price in `currency`, otherwise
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

        (uint256 availableUnits, ) = IProductsModule(_productsModuleAddress).availableUnits(slicerId, productId);

        uint256 price = getAdjustedVRGDALogisticPrice(
            pricingParams.targetPrice,
            productParams.decayConstant,
            toDaysWadUnsafe(block.timestamp - productParams.startTime),
            toWadUnsafe(uint256(productParams.startUnits) + 1),
            productParams.startUnits - availableUnits,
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
