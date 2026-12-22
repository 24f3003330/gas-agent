1. Purpose of the Contract
This library provides the core mathematical logic for a Harberger tax mechanism, which is a dynamic pricing scheme where the price of an asset decreases over time to incentivize efficient allocation. It calculates the periodic tax owed based on the current price and the duration of the period, and determines the new price for the next period by subtracting the tax from the previous price. The implementation uses fixed-point arithmetic to ensure precision when dealing with small values and fractional rates.

2. State
The library is stateless. It does not store any persistent data. It operates purely on input parameters passed to its functions. The data structures `Perwei` and `Period` are defined within the library file but are passed by memory reference; they are not stored in the contract's storage.

3. Functions and Modifiers

**Structs**
*   **Perwei**: A structure representing a fractional rate with a beneficiary.
    *   `numerator`: The numerator of the fraction.
    *   `denominator`: The denominator of the fraction.
    *   `beneficiary`: The address that receives the tax payments.
*   **Period**: A structure representing a time interval.
    *   `start`: The start timestamp of the period.
    *   `end`: The end timestamp of the period.

**Function: `pay`**
*   **Visibility**: Internal, Pure.
*   **Parameters**:
    *   `perwei`: A `Perwei` struct defining the tax rate and beneficiary.
    *   `period`: A `Period` struct defining the time interval.
    *   `prevPrice`: The price of the asset at the start of the period.
*   **Behavior**:
    1.  Calls `getNextPrice` with the provided arguments to calculate the `nextPrice` and `taxes`.
    2.  Checks if the calculated `taxes` are greater than `prevPrice`.
*   **Reverts**:
    *   Reverts with the string `"taxes too high"` if `taxes > prevPrice`.
*   **State Changes**: None (Pure function).
*   **Events**: None.
*   **Return Values**:
    *   `nextPrice`: The calculated price for the next period.
    *   `taxes`: The calculated tax amount for this period.
*   **Edge Cases**:
    *   If `prevPrice` is 0, `taxes` will be 0, and `nextPrice` will be 0. The check `taxes <= prevPrice` (0 <= 0) passes.
    *   If the tax calculation results in a value slightly higher than the price due to rounding or extreme parameters, it reverts.

**Function: `getNextPrice`**
*   **Visibility**: Internal, Pure.
*   **Parameters**:
    *   `perwei`: A `Perwei` struct.
    *   `period`: A `Period` struct.
    *   `price`: The current price of the asset.
*   **Behavior**:
    1.  Calls `taxPerBlock` to calculate the `taxes` for the given period and price.
    2.  Calculates the difference `diff` as `int256(price) - int256(taxes)`.
    3.  If `diff` is less than or equal to 0:
        *   Returns `(0, price)`. This implies that if the tax is greater than or equal to the price, the next price becomes 0, and the tax is set to the entire previous price (capping the tax at the price value).
    4.  If `diff` is greater than 0:
        *   Returns `(uint256(diff), taxes)`. The next price is the remainder after tax, and the tax is the calculated amount.
*   **Reverts**: None directly, but relies on `taxPerBlock` which may revert if denominators are zero (handled by the library call).
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**:
    *   `uint256`: The next price.
    *   `uint256`: The taxes.
*   **Edge Cases**:
    *   If `taxes` equals `price`, `diff` is 0, so it returns `(0, price)`.
    *   If `taxes` is greater than `price`, `diff` is negative, so it returns `(0, price)`. This effectively caps the tax at the price value in the return, although the `pay` function has an explicit check for this scenario.

**Function: `taxPerBlock`**
*   **Visibility**: Internal, Pure.
*   **Parameters**:
    *   `perwei`: A `Perwei` struct.
    *   `period`: A `Period` struct.
    *   `price`: The current price of the asset.
*   **Behavior**:
    1.  Calculates the duration of the period: `diff = period.end - period.start`.
    2.  Calculates the tax using fixed-point division:
        *   Numerator: `price * diff * perwei.numerator`
        *   Denominator: `perwei.denominator * FixedPointMathLib.WAD`
        *   Result is scaled by `FixedPointMathLib.WAD`.
    *   Uses `FixedPointMathLib.fdiv` to perform the division.
*   **Reverts**:
    *   Reverts if `perwei.denominator` is 0 (due to division by zero in `fdiv`).
    *   Reverts if `period.end < period.start` (due to underflow in `period.end - period.start` in Solidity 0.8+).
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**:
    *   `uint256`: The calculated tax amount.
*   **Edge Cases**:
    *   If `period.end == period.start`, `diff` is 0, so tax is 0.
    *   If `price` is 0, tax is 0.
    *   If `perwei.numerator` is 0, tax is 0.

4. Math Details
*   **Fixed-Point Arithmetic**: The library uses `FixedPointMathLib` from solmate. `WAD` is defined as $10^{18}$.
*   **Tax Calculation Formula**:
    $$ \text{tax} = \frac{\text{price} \times (\text{period.end} - \text{period.start}) \times \text{perwei.numerator}}{\text{perwei.denominator} \times 10^{18}} $$
    The result is rounded according to the `fdiv` implementation in `FixedPointMathLib`, which typically truncates towards zero for positive numbers (floor division).
*   **Price Update**:
    *   `nextPrice = max(0, prevPrice - taxes)`.
    *   If `prevPrice - taxes <= 0`, `nextPrice` is 0.
    *   The tax returned in the case where `nextPrice` is 0 is `prevPrice`, not the raw calculated tax. This ensures the tax does not exceed the price in the return value of `getNextPrice`.
*   **Overflow**: Solidity 0.8+ has built-in overflow checks. The multiplication `price * diff * perwei.numerator` could overflow if the values are extremely large. The division by `perwei.denominator * WAD` helps mitigate this, but the intermediate product must fit in `uint256`.
*   **Decimals**: The `Perwei` struct allows for arbitrary precision fractions. The `beneficiary` address is part of the struct but is not used in the mathematical calculations within this library; it is likely used by the calling contract to determine where to send the tax payments.

5. Interactions with Other Contracts
*   **Imports**: The library imports `FixedPointMathLib` from `solmate/utils/FixedPointMathLib.sol`. It relies on this library for the `fdiv` function and the `WAD` constant.
*   **Calling Contracts**: This library is intended to be used by other contracts (e.g., a token or property contract) that implement the Harberger tax mechanism. The calling contract is responsible for:
    *   Maintaining the current price and period.
    *   Calling `pay` or `getNextPrice` to determine the new price and tax.
    *   Transferring the calculated tax amount to the `beneficiary` address specified in the `Perwei` struct.
    *   Updating its internal state with the `nextPrice` and the new period.