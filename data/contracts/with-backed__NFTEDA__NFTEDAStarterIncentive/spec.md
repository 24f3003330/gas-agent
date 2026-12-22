1. Purpose of the Contract
This contract extends the base NFTEDA Dutch auction logic to provide a specific incentive for the creator of an auction. It allows the auction creator to purchase the NFT at a discounted price compared to other bidders during the auction duration. The discount is defined as a percentage of the current auction price and is applied exclusively to the user who initiated the auction.

2. State
The contract maintains the following state variables:
- `auctionCreatorDiscountPercentWad`: A 256-bit unsigned integer representing the discount percentage in WAD format (where 1e18 equals 100%). This value determines how much cheaper the auction creator can buy the item.
- `_pricePercentAfterDiscount`: A 256-bit unsigned integer representing the multiplier for the discounted price in WAD format. It is calculated as 100% minus the discount percentage.
- `auctionState`: A mapping from auction IDs (256-bit unsigned integers) to `AuctionState` structs. Each struct contains:
    - `startTime`: A 96-bit unsigned integer storing the timestamp when the auction started.
    - `starter`: An address storing the account that created the auction.

3. Functions and Modifiers

Constructor
- **Function**: `constructor(uint256 _auctionCreatorDiscountPercentWad)`
- **Caller**: Deployer.
- **Behavior**: Initializes the contract by setting the creator discount. It calls the internal function `_setCreatorDiscount` with the provided argument.
- **Reverts**: None explicitly defined in this function, but relies on the internal function's logic.
- **State Changes**: Sets `auctionCreatorDiscountPercentWad` and `_pricePercentAfterDiscount`.
- **Events**: None.
- **Returns**: None.

`auctionStartTime`
- **Function**: `auctionStartTime(uint256 id)`
- **Visibility**: Public, View, Virtual, Override.
- **Caller**: Any account.
- **Behavior**: Returns the start time of the specified auction.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The `startTime` value from the `auctionState` mapping for the given `id`. If the auction does not exist, it returns 0.

`_setAuctionStartTime`
- **Function**: `_setAuctionStartTime(uint256 id)`
- **Visibility**: Internal, Virtual, Override.
- **Caller**: Internal functions within the contract (typically called when an auction is created).
- **Behavior**: Records the start time and the creator of the auction.
- **Reverts**: None.
- **State Changes**: Updates `auctionState[id]` with the current block timestamp (cast to uint96) and the `msg.sender` address as the `starter`.
- **Events**: None.
- **Returns**: None.

`_clearAuctionState`
- **Function**: `_clearAuctionState(uint256 id)`
- **Visibility**: Internal, Virtual, Override.
- **Caller**: Internal functions within the contract (typically called when an auction ends or is cancelled).
- **Behavior**: Removes the state associated with the specified auction ID.
- **Reverts**: None.
- **State Changes**: Deletes the entry for `id` from the `auctionState` mapping.
- **Events**: None.
- **Returns**: None.

`_auctionCurrentPrice`
- **Function**: `_auctionCurrentPrice(uint256 id, uint256 startTime, INFTEDA.Auction memory auction)`
- **Visibility**: Internal, View, Virtual, Override.
- **Caller**: Internal functions within the contract (typically called to determine the current price for a bid).
- **Behavior**: Calculates the current price of the auction. It first retrieves the standard price from the parent contract (`NFTEDA`). Then, it checks if the current caller (`msg.sender`) is the `starter` of the auction. If they are, it applies the creator discount to the price.
- **Reverts**: None explicitly in this function, but may revert if the parent function reverts.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The calculated price. If the caller is the starter, the price is the standard price multiplied by `_pricePercentAfterDiscount` (rounded up). Otherwise, it is the standard price.
- **Edge Cases**: If the auction state for `id` is empty (i.e., `starter` is the zero address), the discount is not applied because `msg.sender` (a valid address) will not equal the zero address.

`_setCreatorDiscount`
- **Function**: `_setCreatorDiscount(uint256 _auctionCreatorDiscountPercentWad)`
- **Visibility**: Internal, Virtual.
- **Caller**: Internal functions (specifically the constructor).
- **Behavior**: Sets the discount percentage and calculates the corresponding price multiplier.
- **Reverts**: None explicitly defined, but assumes the input is a valid WAD value (0 to 1e18). If the input exceeds 1e18, the subtraction `FixedPointMathLib.WAD - _auctionCreatorDiscountPercentWad` will revert due to underflow (since Solidity 0.8+ has built-in overflow checks).
- **State Changes**: Updates `auctionCreatorDiscountPercentWad` to the input value. Updates `_pricePercentAfterDiscount` to `1e18 - _auctionCreatorDiscountPercentWad`.
- **Events**: None.
- **Returns**: None.

4. Math Details
- **Rounding Direction**: The discount calculation uses `FixedPointMathLib.mulWadUp`, which performs multiplication in WAD format (18 decimal places) and rounds up to the nearest whole number. This ensures that the discounted price is never lower than the exact mathematical result, potentially benefiting the seller slightly in edge cases of fractional wei.
- **Overflow Expectations**: The contract relies on Solidity 0.8+ built-in overflow checks. The subtraction in `_setCreatorDiscount` will revert if the discount percentage is greater than 1e18 (100%). The multiplication in `_auctionCurrentPrice` will revert if the resulting price exceeds the maximum uint256 value, though this is unlikely with standard token prices.
- **Fees/Decimals**: The discount is expressed in WAD (1e18 = 100%). The price calculation maintains the same decimal precision as the underlying token (typically 18 decimals for ERC20, but the contract is agnostic to the token's decimals as it operates on raw integer prices).

5. Interactions with Other Contracts
- **NFTEDA**: This contract inherits from `NFTEDA`. It overrides several virtual functions (`auctionStartTime`, `_setAuctionStartTime`, `_clearAuctionState`, `_auctionCurrentPrice`) to integrate the starter incentive logic. It calls `super._auctionCurrentPrice` to get the base price before applying the discount.
- **INFTEDA**: The contract uses the `INFTEDA.Auction` struct in the signature of `_auctionCurrentPrice`. This struct is defined in the `INFTEDA` interface and contains auction parameters such as start price, end price, and duration.
- **FixedPointMathLib**: The contract imports and uses `FixedPointMathLib` from the solmate library for WAD-based arithmetic operations, specifically `mulWadUp` for the discount calculation and the constant `WAD` for the 100% representation.