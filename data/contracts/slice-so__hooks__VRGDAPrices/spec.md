1. Purpose of the Contract
This contract serves as an abstract base class for implementing a Variable Rate Gradual Dutch Auction (VRGDA) pricing strategy within the Slice protocol. It provides the mathematical logic to calculate dynamic prices for products based on the amount of inventory sold and the elapsed time, ensuring that assets are sold roughly according to a predefined issuance schedule. It also defines the interface for retrieving product-specific parameters and calculating total costs for multi-unit purchases.

2. State
The contract stores a single immutable state variable:
- `_productsModuleAddress`: The address of the `IProductsModule` contract. This address is used to verify user permissions regarding product ownership.

3. Functions, Modifiers, and Internal Logic

**Constructor**
- **Function:** Constructor
- **Arguments:** `productsModuleAddress` (address)
- **Access:** Called once during deployment.
- **Behavior:** Sets the internal immutable variable `_productsModuleAddress` to the provided `productsModuleAddress`.
- **Reverts:** None.
- **State Changes:** Initializes `_productsModuleAddress`.
- **Events:** None.
- **Returns:** None.

**Modifier: `onlyProductOwner`**
- **Arguments:** `slicerId` (uint256), `productId` (uint256)
- **Access:** Internal modifier, intended for use in derived contracts.
- **Behavior:** Checks if the current caller (`msg.sender`) is the owner of the specified product within the specified slicer. It calls the `isProductOwner` function on the contract located at `_productsModuleAddress`.
- **Reverts:** Reverts with the string `"NOT_PRODUCT_OWNER"` if the caller is not the product owner.
- **State Changes:** None.
- **Events:** None.

**Function: `getVRGDAPrice`**
- **Arguments:**
  - `targetPrice` (int256): The target price for a product if sold on pace, scaled by 1e18.
  - `decayConstant` (int256): A precomputed constant used to rewrite a power function as an exponential function.
  - `timeSinceStart` (int256): The time passed since the VRGDA began, scaled by 1e18.
  - `sold` (uint256): The total number of products sold so far.
  - `timeFactor` (int256): A time-dependent factor used to calculate the target sale time.
- **Access:** Public, View, Virtual.
- **Behavior:** Calculates the price of the next unit of the product according to the VRGDA formula.
  1. It calculates the target sale time for the *next* unit (i.e., the `(sold + 1)`-th product) by calling `getTargetSaleTime` with `sold + 1` (converted to a 1e18 scaled integer) and `timeFactor`.
  2. It calculates the time difference by subtracting this target sale time from `timeSinceStart`.
  3. It multiplies `decayConstant` by this time difference using `unsafeWadMul`.
  4. It calculates the exponential of the result from step 3 using `wadExp`.
  5. It multiplies `targetPrice` by the result from step 4 using `wadMul`.
  6. It casts the final result to `uint256`.
- **Reverts:** Reverts if any of the underlying math functions (`wadMul`, `wadExp`, `unsafeWadMul`, `toWadUnsafe`) revert due to overflow or invalid inputs. Note that the main calculation is wrapped in an `unchecked` block, so overflow in the subtraction `timeSinceStart - getTargetSaleTime(...)` will wrap around rather than revert, which is intended behavior for the math.
- **State Changes:** None.
- **Events:** None.
- **Returns:** `uint256` representing the price of the product, scaled by 1e18.
- **Edge Cases:** If `sold` is at the maximum `uint256` value, `sold + 1` will overflow in the unchecked context, potentially leading to incorrect target sale time calculation. However, in practice, `sold` should be well within bounds.

**Function: `getTargetSaleTime`**
- **Arguments:**
  - `sold` (int256): The number of products sold, scaled by 1e18.
  - `timeFactor` (int256): A time-dependent factor.
- **Access:** Public, View, Virtual.
- **Behavior:** This is a stub function in the abstract contract. It must be implemented by derived contracts to return the target time by which the given number of products should be sold. The returned time is relative to the start of the VRGDA (0 means immediate sale) and is scaled by 1e18.
- **Reverts:** None in the base contract. Derived contracts may add reverts.
- **State Changes:** None.
- **Events:** None.
- **Returns:** `int256` representing the target sale time, scaled by 1e18.

**Function: `getAdjustedVRGDAPrice`**
- **Arguments:**
  - `targetPrice` (int256): The target price for a product if sold on pace, scaled by 1e18.
  - `decayConstant` (int256): A precomputed constant used to rewrite a power function as an exponential function.
  - `timeSinceStart` (int256): The time passed since the VRGDA began, scaled by 1e18.
  - `sold` (uint256): The total number of products sold so far.
  - `timeFactor` (int256): A time-dependent factor used to calculate the target sale time.
  - `quantity` (uint256): The number of units to be purchased.
- **Access:** Public, View, Virtual.
- **Behavior:** Calculates the total price for purchasing `quantity` units of the product. It iterates from 0 to `quantity - 1`, summing the price of each individual unit as if they were purchased sequentially. For each iteration `i`, it calls `getVRGDAPrice` with `sold + i` as the `sold` parameter.
- **Reverts:** Reverts if any call to `getVRGDAPrice` reverts.
- **State Changes:** None.
- **Events:** None.
- **Returns:** `uint256` representing the total price for `quantity` units, scaled by 1e18.
- **Edge Cases:** If `quantity` is 0, the loop does not execute, and the function returns 0.

**Function: `productPrice`**
- **Arguments:**
  - `slicerId` (uint256): ID of the slicer being queried.
  - `productId` (uint256): ID of the product being queried.
  - `currency` (address): Currency chosen for the purchase.
  - `quantity` (uint256): Number of units purchased.
  - `buyer` (address): Address of the buyer.
  - `data` (bytes memory): Custom data sent along with the purchase transaction.
- **Access:** Public, View, Virtual, Override.
- **Behavior:** This is a stub function in the abstract contract. It must be implemented by derived contracts to calculate the current product price for a specific slicer, product, and quantity. It should return the price in both ETH and the specified currency.
- **Reverts:** None in the base contract. Derived contracts may add reverts.
- **State Changes:** None.
- **Events:** None.
- **Returns:** `uint256 ethPrice` and `uint256 currencyPrice`.

4. Math Details
- **Scaling:** All time and price values are scaled by 1e18 (WAD).
- **Rounding:** The math functions `wadMul`, `wadExp`, and `unsafeWadMul` from `SignedWadMath` handle rounding. `wadMul` and `wadExp` typically round towards zero or use standard fixed-point arithmetic rounding. `unsafeWadMul` does not check for overflow.
- **Overflow:** The main calculation in `getVRGDAPrice` is wrapped in an `unchecked` block. This means that the subtraction `timeSinceStart - getTargetSaleTime(...)` will wrap around if the result is negative, which is intended to allow for negative exponents in the exponential function. However, overflow in `sold + 1` in `getVRGDAPrice` is also unchecked.
- **Fees:** No fees are calculated in this contract.
- **Decimals:** All inputs and outputs are assumed to be 18-decimal fixed-point numbers.

5. Interactions with Other Contracts
- **`IProductsModule`:** The contract interacts with the `IProductsModule` contract at `_productsModuleAddress` to check product ownership via the `isProductOwner` function. This is used in the `onlyProductOwner` modifier.
- **`SignedWadMath`:** The contract imports and uses functions from `SignedWadMath` for fixed-point arithmetic: `wadExp`, `wadMul`, `unsafeWadMul`, and `toWadUnsafe`.
- **`ISliceProductPrice`:** The contract inherits from the `ISliceProductPrice` interface, which defines the `productPrice` function that must be implemented by derived contracts.