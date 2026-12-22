pragma solidity >=0.8.0;
import { wadExp, wadMul, unsafeWadMul, toWadUnsafe } from "../utils/SignedWadMath.sol";
import { ISliceProductPrice } from "../Slice/interfaces/utils/ISliceProductPrice.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";

/// @title VRGDAPrices
/// @notice Abstract base contract implementing Variable Rate Gradual Dutch Auction (VRGDA)
///         pricing for the Slice protocol. All time and price values are WAD-scaled (1e18).
abstract contract VRGDAPrices is ISliceProductPrice {
    /// @dev Address of the IProductsModule used to verify product ownership.
    address internal immutable _productsModuleAddress;

    /// @param productsModuleAddress Address of the IProductsModule contract.
    constructor(address productsModuleAddress) {
        _productsModuleAddress = productsModuleAddress;
    }

    /// @dev Restricts access to the owner of the given product within the given slicer.
    modifier onlyProductOwner(uint256 slicerId, uint256 productId) {
        require(
            IProductsModule(_productsModuleAddress).isProductOwner(slicerId, productId, msg.sender),
            "NOT_PRODUCT_OWNER"
        );
        _;
    }

    /// @notice Calculates the VRGDA price of the next unit of the product.
    /// @param targetPrice The target price for a product if sold on pace (WAD-scaled).
    /// @param decayConstant Precomputed constant rewriting a power function as an exponential (WAD-scaled).
    /// @param timeSinceStart Time elapsed since the VRGDA began (WAD-scaled).
    /// @param sold Total number of products sold so far.
    /// @param timeFactor Time-dependent factor used to compute the target sale time.
    /// @return The price of the next unit, WAD-scaled.
    function getVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor
    ) public view virtual returns (uint256) {
        unchecked {
            // Target sale time for the (sold + 1)-th unit.
            int256 targetSaleTime = getTargetSaleTime(toWadUnsafe(sold + 1), timeFactor);

            // Time difference; wraps intentionally to allow negative exponents.
            int256 timeDiff = timeSinceStart - targetSaleTime;

            // exponent = decayConstant * timeDiff
            int256 exponent = unsafeWadMul(decayConstant, timeDiff);

            // price = targetPrice * e^exponent
            return uint256(wadMul(targetPrice, wadExp(exponent)));
        }
    }

    /// @notice Returns the target time by which the given number of products should be sold.
    /// @dev Stub in the base contract; must be implemented by derived contracts.
    /// @param sold Number of products sold, WAD-scaled.
    /// @param timeFactor Time-dependent factor.
    /// @return Target sale time relative to the start of the VRGDA, WAD-scaled (0 means immediate).
    function getTargetSaleTime(int256 sold, int256 timeFactor) public view virtual returns (int256) {
        return 0;
    }

    /// @notice Calculates the total price for purchasing `quantity` units, summing the VRGDA
    ///         price of each unit as if purchased sequentially.
    /// @param targetPrice The target price for a product if sold on pace (WAD-scaled).
    /// @param decayConstant Precomputed constant rewriting a power function as an exponential (WAD-scaled).
    /// @param timeSinceStart Time elapsed since the VRGDA began (WAD-scaled).
    /// @param sold Total number of products sold so far.
    /// @param timeFactor Time-dependent factor used to compute the target sale time.
    /// @param quantity Number of units to be purchased.
    /// @return price Total price for `quantity` units, WAD-scaled.
    function getAdjustedVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor,
        uint256 quantity
    ) public view virtual returns (uint256 price) {
        for (uint256 i; i < quantity; ) {
            price += getVRGDAPrice(targetPrice, decayConstant, timeSinceStart, sold + i, timeFactor);
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Returns the price of a product for a given slicer, quantity and currency.
    /// @dev Stub in the base contract; must be implemented by derived contracts.
    /// @param slicerId ID of the slicer being queried.
    /// @param productId ID of the product being queried.
    /// @param currency Currency chosen for the purchase.
    /// @param quantity Number of units purchased.
    /// @param buyer Address of the buyer.
    /// @param data Custom data sent along with the purchase transaction.
    /// @return ethPrice The price in ETH.
    /// @return currencyPrice The price in the specified currency.
    function productPrice(
        uint256 slicerId,
        uint256 productId,
        address currency,
        uint256 quantity,
        address buyer,
        bytes memory data
    ) public view virtual override returns (uint256 ethPrice, uint256 currencyPrice) {
        // Named return values default to zero.
    }
}
