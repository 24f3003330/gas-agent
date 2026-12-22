// SPDX-License-Identifier: MIT
pragma solidity >=0.8.0;

import { wadExp, wadMul, unsafeWadMul, toWadUnsafe } from "../utils/SignedWadMath.sol";
import { ISliceProductPrice } from "../Slice/interfaces/utils/ISliceProductPrice.sol";
import { IProductsModule } from "../Slice/interfaces/IProductsModule.sol";

/// @title Variable Rate Gradual Dutch Auction prices for Slice products
/// @notice Abstract base which prices products according to the amount sold and the time elapsed,
/// so that they are sold roughly in line with an issuance schedule.
/// @dev All time and price values are 18 decimal fixed point numbers (WAD).
abstract contract VRGDAPrices is ISliceProductPrice {
    /// @dev Address of the Slice `ProductsModule`, used to verify product ownership
    address internal immutable _productsModuleAddress;

    /// @param productsModuleAddress Address of the Slice `ProductsModule`
    constructor(address productsModuleAddress) {
        _productsModuleAddress = productsModuleAddress;
    }

    /// @notice Restricts access to the owner of the given product
    /// @param slicerId ID of the slicer
    /// @param productId ID of the product
    modifier onlyProductOwner(uint256 slicerId, uint256 productId) {
        require(
            IProductsModule(_productsModuleAddress).isProductOwner(slicerId, productId, msg.sender),
            "NOT_PRODUCT_OWNER"
        );
        _;
    }

    /// @notice Calculates the price of the next unit of a product according to the VRGDA formula
    /// @param targetPrice Target price of a product if sold on pace, scaled by 1e18
    /// @param decayConstant Precomputed constant used to rewrite a power function as an exponential function
    /// @param timeSinceStart Time passed since the VRGDA began, scaled by 1e18
    /// @param sold Number of products sold so far
    /// @param timeFactor Time-dependent factor used to calculate the target sale time
    /// @return Price of the product, scaled by 1e18
    function getVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor
    ) public view virtual returns (uint256) {
        // Unchecked so that the time difference can be negative or wrap around, as intended by the math
        unchecked {
            // `sold + 1` is the unit being priced. It cannot realistically overflow.
            return uint256(
                wadMul(
                    targetPrice,
                    wadExp(
                        unsafeWadMul(
                            decayConstant, timeSinceStart - getTargetSaleTime(toWadUnsafe(sold + 1), timeFactor)
                        )
                    )
                )
            );
        }
    }

    /// @notice Returns the time by which a given number of products should be sold
    /// @param sold Number of products sold, scaled by 1e18
    /// @param timeFactor Time-dependent factor
    /// @return Target sale time relative to the start of the VRGDA, scaled by 1e18
    function getTargetSaleTime(int256 sold, int256 timeFactor) public view virtual returns (int256);

    /// @notice Calculates the total price of multiple units, as if they were purchased sequentially
    /// @param targetPrice Target price of a product if sold on pace, scaled by 1e18
    /// @param decayConstant Precomputed constant used to rewrite a power function as an exponential function
    /// @param timeSinceStart Time passed since the VRGDA began, scaled by 1e18
    /// @param sold Number of products sold so far
    /// @param timeFactor Time-dependent factor used to calculate the target sale time
    /// @param quantity Number of units to be purchased
    /// @return price Total price of `quantity` units, scaled by 1e18
    function getAdjustedVRGDAPrice(
        int256 targetPrice,
        int256 decayConstant,
        int256 timeSinceStart,
        uint256 sold,
        int256 timeFactor,
        uint256 quantity
    ) public view virtual returns (uint256 price) {
        if (quantity != 0) {
            uint256 i;
            do {
                price += getVRGDAPrice(targetPrice, decayConstant, timeSinceStart, sold + i, timeFactor);

                // Cannot overflow since `i < quantity`
                unchecked {
                    ++i;
                }
            } while (i < quantity);
        }
    }

    /// @notice Returns the current price of a product, to be implemented by derived contracts
    /// @param slicerId ID of the slicer being queried
    /// @param productId ID of the product being queried
    /// @param currency Currency chosen for the purchase
    /// @param quantity Number of units purchased
    /// @param buyer Address of the buyer
    /// @param data Custom data sent along with the purchase transaction
    /// @return ethPrice Price in ETH
    /// @return currencyPrice Price in `currency`
    function productPrice(
        uint256 slicerId,
        uint256 productId,
        address currency,
        uint256 quantity,
        address buyer,
        bytes memory data
    ) public view virtual override returns (uint256 ethPrice, uint256 currencyPrice);
}
