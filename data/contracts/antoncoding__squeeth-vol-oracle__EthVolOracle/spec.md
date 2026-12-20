1. Purpose of the Contract
The `EthVolOracle` contract serves as a read-only oracle that calculates the time-weighted average implied volatility and implied funding rate for Ethereum, derived from the price relationship between the Squeeth perpetual futures token and Wrapped Ether (WETH). It utilizes Uniswap V3 pool data to determine historical price averages and applies specific mathematical transformations to convert these price ratios into volatility and funding metrics. The contract is designed to provide these financial metrics to other smart contracts or off-chain systems without holding any state or managing funds.

2. State
The contract stores the following immutable state variables, which are set once during construction and never change:
*   **squeethController**: The address of the `ISqueethController` contract, which acts as the central registry for Squeeth-related parameters and addresses.
*   **squeethPool**: The address of the Uniswap V3 pool where Squeeth is paired with WETH.
*   **wethPool**: The address of the Uniswap V3 pool where WETH is paired with the quote currency (USDC).
*   **weth**: The address of the Wrapped Ether token.
*   **squeeth**: The address of the Squeeth token.
*   **usdc**: The address of the quote currency token (USDC).

The contract does not store any mutable state. All calculations are performed on-the-fly using external data.

3. Functions

**Constructor**
*   **Input**: `_squeethController` (address).
*   **Caller**: Any address (typically the deployer).
*   **Behavior**:
    1.  Casts the input address to the `ISqueethController` interface.
    2.  Retrieves the `wPowerPerpPool` address from the controller and stores it as `squeethPool`.
    3.  Retrieves the `ethQuoteCurrencyPool` address from the controller and stores it as `wethPool`.
    4.  Retrieves the `weth` token address from the controller and stores it as `weth`.
    5.  Retrieves the `wPowerPerp` token address from the controller and stores it as `squeeth`.
    6.  Retrieves the `quoteCurrency` token address from the controller and stores it as `usdc`.
    7.  Stores the controller address as `squeethController`.
*   **Reverts**: None explicitly defined in the constructor logic, though it will revert if the controller address is invalid or does not implement the required interface methods.
*   **Events**: None.
*   **Returns**: None.

**getEthTwaIV**
*   **Input**: `secondsAgo` (uint32), representing the number of seconds in the past to start the time-weighted average calculation.
*   **Caller**: Any address.
*   **Behavior**:
    1.  Calls the internal function `_fetchSqueethTwap` with `secondsAgo` to get the time-weighted average price of Squeeth in WETH.
    2.  Calls the internal function `_fetchEthTwap` with `secondsAgo` to get the time-weighted average price of WETH in USDC.
    3.  If the WETH/USDC price is greater than the Squeeth/WETH price, it returns 0.
    4.  Calculates the ratio of Squeeth price to WETH price using fixed-point division (dividing by 1e18).
    5.  Computes the natural logarithm of this ratio.
    6.  Multiplies the logarithm by a constant multiplier (365 / 17.5, scaled by 1e19).
    7.  Computes the square root of the result.
*   **Reverts**:
    *   Reverts if the underlying Uniswap pool data is insufficient for the requested `secondsAgo` period. The `OracleLibrary.consultArithmeticMeanTick` function will revert with the string `"OLD"` if the requested time period extends before the first tick observation stored in the pool.
*   **State Changes**: None.
*   **Events**: None.
*   **Returns**: `impliedVol` (uint256), the implied volatility scaled by 1e18 (where 1e18 represents 100%).

**getImpliedFunding**
*   **Input**: `secondsAgo` (uint32), representing the number of seconds in the past to start the time-weighted average calculation.
*   **Caller**: Any address.
*   **Behavior**:
    1.  Calls the internal function `_fetchSqueethTwap` with `secondsAgo` to get the time-weighted average price of Squeeth in WETH.
    2.  Calls the internal function `_fetchEthTwap` with `secondsAgo` to get the time-weighted average price of WETH in USDC.
    3.  If the WETH/USDC price is greater than the Squeeth/WETH price, OR if the WETH/USDC price is exactly 0, it returns 0.
    4.  Calculates the ratio of Squeeth price to WETH price using fixed-point division (dividing by 1e18).
    5.  Computes the natural logarithm of this ratio.
    6.  Multiplies the logarithm by 10.
    7.  Divides the result by 175.
*   **Reverts**:
    *   Reverts if the underlying Uniswap pool data is insufficient for the requested `secondsAgo` period. The `OracleLibrary.consultArithmeticMeanTick` function will revert with the string `"OLD"` if the requested time period extends before the first tick observation stored in the pool.
*   **State Changes**: None.
*   **Events**: None.
*   **Returns**: `impliedFunding` (uint256), the implied funding rate scaled by 1e18 (where 1e18 represents 100%).

**fetchSqueethTwap**
*   **Input**: `secondsAgo` (uint32), representing the number of seconds in the past to start the time-weighted average calculation.
*   **Caller**: Any address.
*   **Behavior**:
    1.  Calls the internal function `_fetchSqueethTwap` with `secondsAgo`.
*   **Reverts**:
    *   Reverts if the underlying Uniswap pool data is insufficient for the requested `secondsAgo` period. The `OracleLibrary.consultArithmeticMeanTick` function will revert with the string `"OLD"` if the requested time period extends before the first tick observation stored in the pool.
*   **State Changes**: None.
*   **Events**: None.
*   **Returns**: The time-weighted average price of Squeeth in WETH, scaled by 1e18.

**fetchEthTwap**
*   **Input**: `secondsAgo` (uint32), representing the number of seconds in the past to start the time-weighted average calculation.
*   **Caller**: Any address.
*   **Behavior**:
    1.  Calls the internal function `_fetchEthTwap` with `secondsAgo`.
*   **Reverts**:
    *   Reverts if the underlying Uniswap pool data is insufficient for the requested `secondsAgo` period. The `OracleLibrary.consultArithmeticMeanTick` function will revert with the string `"OLD"` if the requested time period extends before the first tick observation stored in the pool.
*   **State Changes**: None.
*   **Events**: None.
*   **Returns**: The time-weighted average price of WETH in USDC, scaled by 1e18.

4. Math Details

**Scaling and Decimals**
*   All returned prices and rates are scaled by 1e18 (WAD).
*   The `squeeth` and `weth` tokens both have 18 decimals.
*   The `usdc` token has 6 decimals.
*   The Uniswap V3 pools use 96-bit fixed-point prices.

**_fetchSqueethTwap Calculation**
1.  **Raw TWAP**: Calculates the time-weighted average price of Squeeth in WETH from the `squeethPool`.
    *   The `amountIn` parameter for the oracle query is set to 1e22. This is 1e18 (1 WETH) multiplied by 1e4 (Squeeth's specific scaling factor mentioned in comments).
    *   The oracle returns the amount of WETH received for this amount of Squeeth.
2.  **Normalization**: The raw price is divided by the `normalizationFactor` retrieved from the `squeethController`.
    *   The division is performed using `divWadDown`, which performs fixed-point division (dividing by 1e18) and rounds down.
    *   Since Squeeth and WETH have the same decimals, the result is directly the price of 1 Squeeth in WETH, scaled by 1e18.

**_fetchEthTwap Calculation**
1.  **Raw TWAP**: Calculates the time-weighted average price of WETH in USDC from the `wethPool`.
    *   The `amountIn` parameter for the oracle query is set to 1e30. This is 1e18 (1 WETH) multiplied by 1e12 (to account for the decimal difference between WETH (18) and USDC (6), effectively scaling the output to 1e18).
    *   The oracle returns the amount of USDC received for this amount of WETH.
    *   The result is the price of 1 WETH in USDC, scaled by 1e18.

**getEthTwaIV Calculation**
1.  **Ratio**: Computes `squeethEth / ethUsd` using `divWadDown`. This divides the Squeeth/WETH price by the WETH/USDC price. Note: This effectively cancels out the WETH unit, leaving a dimensionless ratio of Squeeth price relative to the USD value of WETH, but scaled by 1e18.
2.  **Logarithm**: Computes the natural logarithm (`ln`) of the ratio.
3.  **Multiplier**: Multiplies the logarithm by `multiplier`. The multiplier is calculated as `(365 * 1e19) / 175`. This is equivalent to `365 / 17.5` scaled by 1e19.
4.  **Square Root**: Computes the square root of the result.
5.  **Rounding**: The `ln` and `sqrt` functions in `FixedPointMathLib` typically round down or to the nearest integer depending on the specific implementation, but `divWadDown` explicitly rounds down. The final result is an integer representing the volatility scaled by 1e18.

**getImpliedFunding Calculation**
1.  **Ratio**: Computes `squeethEth / ethUsd` using `divWadDown`.
2.  **Logarithm**: Computes the natural logarithm (`ln`) of the ratio.
3.  **Scaling**: Multiplies the logarithm by 10.
4.  **Division**: Divides the result by 175. This is integer division, which truncates the remainder (rounds down).
5.  **Result**: The final result is the implied funding rate scaled by 1e18.

**Edge Cases**
*   If `ethUsd` is 0, `getImpliedFunding` returns 0 to avoid division by zero.
*   If `ethUsd` is greater than `squeethEth`, both `getEthTwaIV` and `getImpliedFunding` return 0. This condition implies that the Squeeth price is lower than the WETH price in USD terms, which might indicate a negative funding rate or a specific market condition where the formula yields a negative value under the square root (for volatility) or a negative funding rate. Since the functions return unsigned integers, negative results are clamped to 0.
*   If the requested `secondsAgo` is larger than the time elapsed since the pool's first observation, the oracle functions revert with `"OLD"`.

5. Interactions with Other Contracts

**ISqueethController**
*   The contract interacts with the `ISqueethController` interface to retrieve immutable configuration data.
*   **Constructor**: Calls `wPowerPerpPool()`, `ethQuoteCurrencyPool()`, `weth()`, `wPowerPerp()`, and `quoteCurrency()` to initialize state variables.
*   **_fetchSqueethTwap**: Calls `normalizationFactor()` to retrieve the current normalization factor for Squeeth. This value is used to adjust the raw pool price to the correct Squeeth price.

**IUniswapV3Pool**
*   The contract interacts with two Uniswap V3 pools: `squeethPool` and `wethPool`.
*   It does not call pool functions directly but uses the `OracleLibrary` to query these pools.
*   **OracleLibrary.consultArithmeticMeanTick**: This function is called with the pool address and `secondsAgo`. It reads the tick observations from the pool to calculate the arithmetic mean tick over the specified time period.
*   **OracleLibrary.getQuoteAtTick**: This function is called with the mean tick, the `amountIn`, and the base/quote token addresses. It converts the tick into a price and calculates the output amount for the given input amount.

**IERC20**
*   The contract imports the `IERC20` interface but does not directly call any ERC20 functions (such as `balanceOf` or `transfer`). The token addresses are stored for reference and passed to the `OracleLibrary` functions, which may use them to determine token decimals or other metadata if required by the library's implementation. In this specific contract, the decimals are hardcoded in the `amountIn` parameters (1e22 and 1e30), so direct ERC20 calls are not made by `EthVolOracle` itself.