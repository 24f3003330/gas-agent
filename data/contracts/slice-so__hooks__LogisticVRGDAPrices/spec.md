1. Purpose of the Contract
This contract implements a pricing strategy for a "Logistic Variable Rate Gradual Dutch Auction" (VRGDA) within the Slice protocol. It calculates dynamic prices for digital products that decay over time and adjust based on the quantity of units remaining, utilizing a logistic curve to model the issuance rate. The contract stores specific parameters for each product and provides a view function to determine the total cost for purchasing a specific quantity of units in a given currency.

2. State
The contract maintains the following state:
- A nested mapping that associates a `slicerId` and a `productId` with a `LogisticProductParams` struct.
- The `LogisticProductParams` struct contains:
  - `startTime`: The timestamp when the pricing parameters were set.
  - `startUnits`: The total number of available units at the time the parameters were set.
  - `decayConstant`: A pre-computed logarithmic constant used for price decay calculations.
  - `pricingParams`: A mapping from a currency address to a `LogisticVRGDAParams` struct.
- The `LogisticVRGDAParams` struct contains:
  - `targetPrice`: The target price for the product if sold on pace, scaled by 1e18.
  - `timeScale`: A factor controlling the steepness of the logistic curve, scaled by 1e18.

3. Functions and Modifiers

**Constructor**
- **Function:** `constructor`
- **Arguments:** `productsModuleAddress` (address)
- **Access:** Public (implicit during deployment)
- **Behavior:** Initializes the parent contract `VRGDAPrices` with the provided `productsModuleAddress`. It does not perform any additional state changes or emit events.

**setProductPrice**
- **Function:** `setProductPrice`
- **Arguments:**
  - `slicerId` (uint256): ID of the slicer.
  - `productId` (uint256): ID of the product.
  - `currencies` (address[]): Array of currency addresses.
  - `targetPrices` (int256[]): Array of target prices corresponding to the currencies.
  - `priceDecayPercent` (int256): Percentage price decay per unit of time, scaled by 1e18.
  - `timeScale` (int256): Time scale factor for the logistic curve, scaled by 1e18.
- **Access:** External. Restricted by the `onlyProductOwner(slicerId, productId)` modifier. Only the owner of the product can call this function.
- **Revert Conditions:**
  - Reverts with string `"INVALID_INPUTS"` if the length of `targetPrices` does not equal the length of `currencies`.
  - Reverts with string `"NON_NEGATIVE_DECAY_CONSTANT"` if the calculated `decayConstant` is not strictly less than zero. The `decayConstant` is calculated as the natural logarithm of (1e18 minus `priceDecayPercent`).
  - Reverts with string `"NON_FINITE_AVAILABILITY"` if the product has infinite availability. This is determined by calling the `availableUnits` function on the `IProductsModule` contract.
- **State Changes:**
  - Updates `_productParams[slicerId][productId].startTime` to the current block timestamp.
  - Updates `_productParams[slicerId][productId].startUnits` to the current `availableUnits` retrieved from the `IProductsModule`.
  - Updates `_productParams[slicerId][productId].decayConstant` to the calculated `decayConstant`.
  - For each currency in the `currencies` array, updates `_productParams[slicerId][productId].pricingParams[currency]` with a new `LogisticVRGDAParams` struct containing the corresponding `targetPrice` and the provided `timeScale`.
- **Events:** None.
- **Return Values:** None.

**getVRGDALogisticPrice**
- **Function:** `getVRGDALogisticPrice`
- **Arguments:**
  - `targetPrice` (int256): Target price scaled by 1e18.
  - `decayConstant` (int256): Pre-computed decay constant.
  - `timeSinceStart` (int256): Time passed since start, scaled by 1e18.
  - `logisticLimit` (int256): Maximum number of products to sell plus 1, scaled by 1e18.
  - `logisticLimitDouble` (int256): Maximum number of products to sell plus 1, multiplied by 2, scaled by 1e18.
  - `sold` (uint256): Total number of products sold so far.
  - `timeFactor` (int256): Time-dependent factor for target sale time calculation.
- **Access:** Public. Pure function.
- **Revert Conditions:** None explicitly defined, but relies on underlying math functions which may revert on overflow/underflow or division by zero.
- **State Changes:** None.
- **Events:** None.
- **Return Values:** Returns a `uint256` representing the price of a single product according to the VRGDA formula, scaled by 1e18.
- **Logic:**
  - Calculates the target sale time for the specific unit index (`sold + 1`) using `getTargetSaleTime`.
  - Computes the exponent as the product of `decayConstant` and the difference between `timeSinceStart` and the calculated target sale time.
  - Returns the product of `targetPrice` and the exponential of the computed exponent.

**getAdjustedVRGDALogisticPrice**
- **Function:** `getAdjustedVRGDALogisticPrice`
- **Arguments:**
  - `targetPrice` (int256): Target price scaled by 1e18.
  - `decayConstant` (int256): Pre-computed decay constant.
  - `timeSinceStart` (int256): Time passed since start, scaled by 1e18.
  - `logisticLimit` (int256): Maximum number of products to sell plus 1, scaled by 1e18.
  - `sold` (uint256): Total number of products sold so far.
  - `timeFactor` (int256): Time-dependent factor for target sale time calculation.
  - `quantity` (uint256): Number of units to purchase.
- **Access:** Public. Pure function.
- **Revert Conditions:** None explicitly defined, but relies on `getVRGDALogisticPrice`.
- **State Changes:** None.
- **Events:** None.
- **Return Values:** Returns a `uint256` representing the total price for the specified `quantity` of units, scaled by 1e18.
- **Logic:**
  - Iterates from 0 to `quantity - 1`.
  - For each iteration `i`, it calls `getVRGDALogisticPrice` with `sold + i` as the sold count.
  - Sums the individual prices to produce the total price.

**getTargetSaleTime**
- **Function:** `getTargetSaleTime`
- **Arguments:**
  - `saleFactor` (int256): Sales-dependent factor.
  - `timeFactor` (int256): Time-dependent factor.
- **Access:** Public. Pure function. Overrides parent implementation.
- **Revert Conditions:** None explicitly defined, but relies on `wadLn` and `unsafeWadDiv`.
- **State Changes:** None.
- **Events:** None.
- **Return Values:** Returns an `int256` representing the target time the products should be sold by, scaled by 1e18. A value of 0 means immediate sale.
- **Logic:**
  - Calculates the natural logarithm of (`saleFactor` minus 1e18).
  - Divides the result by `timeFactor`.
  - Negates the result.

**productPrice**
- **Function:** `productPrice`
- **Arguments:**
  - `slicerId` (uint256): ID of the slicer.
  - `productId` (uint256): ID of the product.
  - `currency` (address): Currency chosen for purchase.
  - `quantity` (uint256): Number of units purchased.
  - `address`: Unused parameter.
  - `bytes memory`: Unused parameter.
- **Access:** Public. View function. Overrides parent implementation.
- **Revert Conditions:**
  - Reverts with string `"PRODUCT_UNSET"` if `productParams.startTime` is 0.
- **State Changes:** None.
- **Events:** None.
- **Return Values:** Returns a tuple of two `uint256` values: `ethPrice` and `currencyPrice`.
- **Logic:**
  - Retrieves the `LogisticProductParams` for the given `slicerId` and `productId`.
  - Retrieves the `LogisticVRGDAParams` for the specified `currency`.
  - Calls `IProductsModule.availableUnits` to get the current `availableUnits`.
  - Calculates `sold` as `startUnits - availableUnits`.
  - Calculates `timeSinceStart` as the difference between the current block timestamp and `startTime`, converted to days and scaled by 1e18.
  - Calculates `logisticLimit` as `startUnits + 1`, scaled by 1e18.
  - If `currency` is the zero address, it calculates `ethPrice` using `getAdjustedVRGDALogisticPrice` and leaves `currencyPrice` as 0.
  - If `currency` is not the zero address, it calculates `currencyPrice` using `getAdjustedVRGDALogisticPrice` and leaves `ethPrice` as 0.

4. Math Details
- **Scaling:** All price and time parameters are scaled by 1e18 (WAD).
- **Rounding:** The underlying `SignedWadMath` library functions handle rounding. `wadMul`, `wadExp`, `wadLn`, and `unsafeWadDiv` typically round towards zero or use specific fixed-point arithmetic rules inherent to the library. The specification does not define custom rounding beyond the library's behavior.
- **Overflow/Underflow:** The contract uses `unchecked` blocks for internal calculations in `getVRGDALogisticPrice` and `getAdjustedVRGDALogisticPrice` to avoid overhead, assuming inputs are valid. However, the `SignedWadMath` functions themselves may revert on overflow/underflow.
- **Fees:** No fees are calculated within this contract.
- **Decimals:** All values are treated as 18-decimal fixed-point numbers.

5. Interactions with Other Contracts
- **IProductsModule:** The contract interacts with an external contract at `_productsModuleAddress` (set in the constructor). It calls the `availableUnits(slicerId, productId)` function to retrieve the current number of available units and a boolean indicating if the availability is infinite. This is used in `setProductPrice` to validate inputs and set initial state, and in `productPrice` to determine the number of units sold.