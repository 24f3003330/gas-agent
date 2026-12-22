1. Purpose of the Contract

The `YieldSpaceAMO` contract serves as an Automated Market Maker (AMO) for the Frax Finance ecosystem, specifically designed to manage the liquidity and price stability of `fyFRAX` tokens (yield-bearing Frax) against the base `FRAX` token. It facilitates the minting and burning of `fyFRAX` using `FRAX` as collateral via the Yield Protocol's Ladle and Cauldron contracts, while simultaneously managing liquidity in external AMM pools to influence interest rates. The contract acts as a custodian for assets, allowing governance to execute complex operations such as adding/removing liquidity, adjusting rates, and tracking the total value of assets held in various forms (direct holdings, collateral, and LP positions).

2. State Variables

The contract maintains the following state:

*   **`FRAX`**: An immutable reference to the `IFrax` token contract.
*   **`amoMinter`**: A mutable reference to the `IFraxAMOMinter` contract, which acts as a gateway for certain operations and holds the timelock address.
*   **`timelockAddress`**: A mutable address representing the governance timelock, used for access control.
*   **`custodianAddress`**: A mutable address, currently unused in the provided logic but stored for potential future use or external reference.
*   **`ladle`**: A mutable reference to the `ILadle` contract (Yield Protocol's main entry point for vault operations).
*   **`cauldron`**: An immutable reference to the `ICauldron` contract (Yield Protocol's core debt/collateral engine), derived from the Ladle during construction.
*   **`fraxJoin`**: An immutable address of the Frax Join contract, used to deposit `FRAX` as collateral.
*   **`series`**: A mapping from a 6-byte series ID (`bytes6`) to a `Series` struct. Each `Series` struct contains:
    *   `vaultId`: A 12-byte identifier for the specific debt/collateral vault associated with this series.
    *   `fyToken`: A reference to the `IFYToken` contract for this specific series.
    *   `pool`: A reference to the `IPool` (AMM) contract for this specific series.
    *   `maturity`: A 96-bit unsigned integer representing the maturity timestamp of the `fyToken`.
*   **`_seriesIterator`**: An internal array of `bytes6` series IDs, used to iterate over all active series in the `series` mapping.
*   **`currentAMOmintedFRAX`**: A 256-bit unsigned integer tracking the total amount of `FRAX` minted by the AMO (currently initialized to 0 and not updated in the provided functions).
*   **`currentAMOmintedFyFRAX`**: A 256-bit unsigned integer tracking the total amount of `fyFRAX` minted by the AMO (currently initialized to 0 and not updated in the provided functions).

3. Functions

**Constructor**
*   **Parameters**: `_ownerAddress` (address), `_amoMinterAddress` (address), `_yieldLadle` (address), `_yieldFraxJoin` (address), `_frax` (address).
*   **Access**: Only callable during deployment.
*   **Behavior**:
    *   Initializes the `Owned` base contract with `_ownerAddress`.
    *   Sets `FRAX` to the `IFrax` interface of `_frax`.
    *   Sets `amoMinter` to the `IFraxAMOMinter` interface of `_amoMinterAddress`.
    *   Retrieves the `timelockAddress` from the `amoMinter` contract.
    *   Sets `ladle` to the `ILadle` interface of `_yieldLadle`.
    *   Retrieves the `cauldron` address from the `ladle` contract and sets the immutable `cauldron` variable.
    *   Sets `fraxJoin` to `_yieldFraxJoin`.
    *   Initializes `currentAMOmintedFRAX` and `currentAMOmintedFyFRAX` to 0.
*   **Reverts**: None explicitly defined in the constructor logic itself, but standard Solidity checks apply.

**`showAllocations(bytes6 seriesId)`**
*   **Type**: View.
*   **Access**: Public.
*   **Parameters**: `seriesId` (bytes6).
*   **Behavior**:
    *   Retrieves the `Series` struct for `seriesId`.
    *   Reverts if the `vaultId` in the series is zero (indicating the series does not exist).
    *   Calculates and returns an array of 6 `uint256` values representing the distribution of assets:
        1.  `fraxInContract`: Balance of `FRAX` held directly by the AMO.
        2.  `fraxAsCollateral`: The `ink` (collateral balance) of the vault associated with this series, retrieved from the `cauldron`.
        3.  `fraxInLP`: The proportional share of `FRAX` in the AMM pool that belongs to the AMO. Calculated as `(FRAX.balanceOf(pool) * AMO.poolBalance) / pool.totalSupply`. If `pool.totalSupply` is 0, this is 0.
        4.  `fyFraxInContract`: Balance of `fyToken` held directly by the AMO.
        5.  `fyFraxInLP`: The proportional share of `fyToken` in the AMM pool that belongs to the AMO. Calculated as `(fyToken.balanceOf(pool) * AMO.poolBalance) / pool.totalSupply`. If `pool.totalSupply` is 0, this is 0.
        6.  `LPOwned`: The number of LP tokens held by the AMO in the pool.
*   **Reverts**: `"Series not found"` if the series ID is not registered.
*   **Returns**: `uint256[6]`.

**`fraxValue(bytes6 seriesId, uint256 fyFraxAmount)`**
*   **Type**: View.
*   **Access**: Public.
*   **Parameters**: `seriesId` (bytes6), `fyFraxAmount` (uint256).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   If the current block timestamp is greater than the series `maturity`, the value is 1:1 with `FRAX` (returns `fyFraxAmount`).
    *   If before maturity:
        *   Retrieves the current debt (`art`) from the `cauldron` for the series' vault.
        *   If `debt` is greater than `fyFraxAmount`, the value is 1:1 (returns `fyFraxAmount`).
        *   If `debt` is less than or equal to `fyFraxAmount`:
            *   The portion of `fyFraxAmount` equal to `debt` is valued at 1:1.
            *   The surplus (`fyFraxAmount - debt`) is valued by calling `sellFYTokenPreview` on the pool.
            *   If the preview call succeeds, the total value is `debt + fraxBought`.
            *   If the preview call fails (catches any error), the surplus is valued at 0, so the total value is just `debt`.
*   **Reverts**: None explicitly, but relies on external calls.
*   **Returns**: `uint256` (fraxAmount).

**`currentFrax()`**
*   **Type**: View.
*   **Access**: Public.
*   **Behavior**:
    *   Starts with the direct `FRAX` balance of the AMO.
    *   Iterates through all series in `_seriesIterator`.
    *   For each series:
        *   Calculates the AMO's share of the pool (using 18-decimal precision: `(1e18 * AMO.poolBalance) / pool.totalSupply`).
        *   Adds the proportional `FRAX` value from the pool: `(FRAX.balanceOf(pool) * poolShare) / 1e18`.
        *   Calculates the total `fyFrax` held by the AMO (direct balance + proportional pool share).
        *   Adds the `fraxValue` of this total `fyFrax` amount (using the logic described in `fraxValue`).
*   **Returns**: `uint256` (total value in FRAX terms).

**`dollarBalances()`**
*   **Type**: View.
*   **Access**: Public.
*   **Behavior**:
    *   Calculates `valueAsFrax` using `currentFrax()`.
    *   Calculates `valueAsCollateral` by multiplying `valueAsFrax` by `FRAX.global_collateral_ratio()` and dividing by 1,000,000. This assumes the global collateral ratio is expressed with 6 decimals.
*   **Returns**: `uint256` (valueAsFrax), `uint256` (valueAsCollateral).

**`seriesIterator()`**
*   **Type**: View.
*   **Access**: External.
*   **Behavior**: Returns the entire internal `_seriesIterator` array.
*   **Returns**: `bytes6[]`.

**`addSeries(bytes6 seriesId, IFYToken fyToken, IPool pool)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov` (Caller must be `timelockAddress` or `owner`).
*   **Parameters**: `seriesId` (bytes6), `fyToken` (IFYToken), `pool` (IPool).
*   **Behavior**:
    *   Verifies that the `pool` address matches the pool registered in the `ladle` for this `seriesId`.
    *   Verifies that the `fyToken` address matches the fyToken registered in the `cauldron` for this `seriesId`.
    *   Calls `ladle.build` with `seriesId`, the constant `FRAX_ILK_ID` (0x313800000000), and 0 to generate a `vaultId`.
    *   Stores a new `Series` struct in the `series` mapping with the generated `vaultId`, provided `fyToken`, provided `pool`, and the `maturity` from the `fyToken` contract.
    *   Appends `seriesId` to the `_seriesIterator` array.
    *   Emits `SeriesAdded(seriesId)`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Mismatched pool"` if the pool does not match the Ladle's record.
    *   `"Mismatched fyToken"` if the fyToken does not match the Cauldron's record.
*   **Events**: `SeriesAdded(bytes6 seriesId)`.

**`removeSeries(bytes6 seriesId, uint256 seriesIndex)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `seriesIndex` (uint256).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists (`vaultId` is not zero).
    *   Verifies that `seriesId` at `seriesIndex` in `_seriesIterator` matches the provided `seriesId`.
    *   Verifies that the AMO holds zero balance of `fyToken` for this series.
    *   Verifies that the AMO holds zero balance of LP tokens for this series' pool.
    *   Deletes the entry from the `series` mapping.
    *   Removes `seriesId` from `_seriesIterator` by replacing the element at `seriesIndex` with the last element and popping the last element.
    *   Emits `SeriesRemoved(seriesId)`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
    *   `"Index mismatch"` if the index does not correspond to the series ID.
    *   `"Outstanding fyToken balance"` if the AMO still holds fyTokens.
    *   `"Outstanding pool balance"` if the AMO still holds LP tokens.
*   **Events**: `SeriesRemoved(bytes6 seriesId)`.

**`mintFyFrax(bytes6 seriesId, uint128 fraxAmount)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `fraxAmount` (uint128).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists.
    *   Calls the internal `_mintFyFrax` function with the series, the AMO's address as the recipient, and `fraxAmount`.
    *   Returns the amount of `fyFrax` actually minted (which may be less than `fraxAmount` if existing fyFrax was used).
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
*   **Returns**: `uint128` (fyFraxMinted).

**`burnFyFrax(bytes6 seriesId, uint128 fyFraxAmount)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `fyFraxAmount` (uint128).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists.
    *   Calls the internal `_burnFyFrax` function with the series, the AMO's address as the recipient of recovered FRAX, and `fyFraxAmount`.
    *   Returns the amount of FRAX recovered and the amount of fyFrax stored (if any surplus remained before maturity).
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
*   **Returns**: `uint256` (fraxAmount), `uint128` (fyFraxStored).

**`increaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFraxReceived)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `fraxAmount` (uint128), `minFraxReceived` (uint128).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists.
    *   Mints `fyFrax` directly into the AMM pool (using `_mintFyFrax` with the pool address as recipient) for `fraxAmount`.
    *   Sells the `fyFrax` in the pool for `FRAX` using `pool.sellFYToken`, specifying `minFraxReceived` as the slippage protection.
    *   Emits `RatesIncreased(fraxAmount, fraxReceived)`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
    *   Reverts from `pool.sellFYToken` if the minimum received is not met.
*   **Events**: `RatesIncreased(uint256 fraxUsed, uint256 fraxReceived)`.
*   **Returns**: `uint256` (fraxReceived).

**`decreaseRates(bytes6 seriesId, uint128 fraxAmount, uint128 minFyFraxReceived)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `fraxAmount` (uint128), `minFyFraxReceived` (uint128).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists.
    *   Transfers `fraxAmount` of `FRAX` from the AMO to the AMM pool.
    *   Buys `fyFrax` from the pool using `pool.sellBase`, specifying `minFyFraxReceived` as slippage protection.
    *   Burns the received `fyFrax` using `_burnFyFrax`, recovering `FRAX` collateral.
    *   Emits `RatesDecreased(fraxAmount, fraxReceived)`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
    *   Reverts from `pool.sellBase` if the minimum received is not met.
*   **Events**: `RatesDecreased(uint256 fraxUsed, uint256 fraxReceived)`.
*   **Returns**: `uint256` (fraxReceived), `uint256` (fyFraxStored).

**`addLiquidityToAMM(bytes6 seriesId, uint128 fraxAmount, uint128 fyFraxAmount, uint256 minRatio, uint256 maxRatio)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `fraxAmount` (uint128), `fyFraxAmount` (uint128), `minRatio` (uint256), `maxRatio` (uint256).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists.
    *   Mints `fyFrax` directly into the AMM pool for `fyFraxAmount` (using `_mintFyFrax`).
    *   Transfers `fraxAmount` of `FRAX` from the AMO to the AMM pool.
    *   Calls `pool.mint` to add liquidity, receiving LP tokens. The function accepts `minRatio` and `maxRatio` to ensure the pool's price ratio remains within bounds.
    *   Emits `LiquidityAdded(fraxUsed, poolMinted)`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
    *   Reverts from `pool.mint` if the ratio constraints are violated.
*   **Events**: `LiquidityAdded(uint256 fraxUsed, uint256 poolMinted)`.
*   **Returns**: `uint256` (fraxUsed), `uint256` (poolMinted).

**`removeLiquidityFromAMM(bytes6 seriesId, uint256 poolAmount, uint256 minRatio, uint256 maxRatio)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `seriesId` (bytes6), `poolAmount` (uint256), `minRatio` (uint256), `maxRatio` (uint256).
*   **Behavior**:
    *   Retrieves the `Series` struct.
    *   Verifies the series exists.
    *   Transfers `poolAmount` of LP tokens from the AMO to the pool.
    *   Calls `pool.burn` to remove liquidity, receiving `FRAX` and `fyFrax`.
    *   Burns the received `fyFrax` using `_burnFyFrax`, recovering `FRAX` collateral.
    *   Emits `LiquidityRemoved(fraxReceived, poolAmount)`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Series not found"` if the series does not exist.
    *   Reverts from `pool.burn` if the ratio constraints are violated.
*   **Events**: `LiquidityRemoved(uint256 fraxReceived, uint256 poolBurned)`.
*   **Returns**: `uint256` (fraxReceived), `uint256` (fyFraxStored).

**`setAMOMinter(IFraxAMOMinter _amoMinter)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `_amoMinter` (IFraxAMOMinter).
*   **Behavior**:
    *   Updates the `amoMinter` variable.
    *   Retrieves the new `timelockAddress` from the new minter contract.
    *   Verifies the new `timelockAddress` is not zero.
    *   Emits `AMOMinterSet(address(_amoMinter))`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   `"Invalid timelock"` if the new minter's timelock address is zero.
*   **Events**: `AMOMinterSet(address amoMinterAddress)`.

**`setLadle(ILadle _ladle)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `_ladle` (ILadle).
*   **Behavior**:
    *   Updates the `ladle` variable.
    *   Emits `LadleSet(address(_ladle))`.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
*   **Events**: `LadleSet(address ladleAddress)`.

**`execute(address to, uint256 value, bytes calldata data)`**
*   **Type**: State-changing.
*   **Access**: `onlyByOwnGov`.
*   **Parameters**: `to` (address), `value` (uint256), `data` (bytes).
*   **Behavior**:
    *   Performs a low-level call to the `to` address with the specified `value` and `data`.
    *   Returns the success status and the returned data.
*   **Reverts**:
    *   `"Not owner or timelock"` if caller is not authorized.
    *   Does not revert if the external call fails; it returns `false` and the error data.
*   **Returns**: `bool` (success), `bytes` (result).

4. Math Details

*   **Decimals**: The contract assumes `FRAX` and `fyFRAX` tokens use 18 decimal places. The `global_collateral_ratio` from the `FRAX` contract is assumed to have 6 decimal places.
*   **Rounding**:
    *   In `showAllocations` and `currentFrax`, calculations involving pool shares use integer division. For example, `(balance * share) / totalSupply`. This truncates the result, effectively rounding down.
    *   In `dollarBalances`, the calculation `(valueAsFrax * ratio) / 1e6` truncates the result, rounding down.
*   **Overflow**: The contract uses Solidity 0.8.13, which includes built-in overflow checks. All arithmetic operations will revert if they result in an overflow or underflow.
*   **Fees**: The contract itself does not charge fees. Fees are determined by the external AMM pools (`IPool`) and the Yield Protocol contracts (`ILadle`, `ICauldron`). The `minFraxReceived` and `minFyFraxReceived` parameters in `increaseRates` and `decreaseRates` act as slippage protections rather than fee mechanisms.

5. Interactions with Other Contracts

*   **`IFrax`**: Used to check balances, transfer tokens, and retrieve the `global_collateral_ratio`.
*   **`IFraxAMOMinter`**: Used to retrieve the `timelock_address` for access control. The contract does not call other functions on this interface in the provided code.
*   **`ILadle`**: Used to:
    *   Retrieve the `cauldron` address during construction.
    *   Check the registered pool for a series ID in `addSeries`.
    *   Build a new vault ID in `addSeries`.
    *   Pour (deposit collateral and borrow debt) in `_mintFyFrax`.
    *   Pour (repay debt and withdraw collateral) in `_burnFyFrax`.
*   **`ICauldron`**: Used to:
    *   Retrieve the `fyToken` address for a series ID in `addSeries`.
    *   Retrieve the debt (`art`) and collateral (`ink`) balances for a vault in `showAllocations`, `fraxValue`, and `_burnFyFrax`.
*   **`IFYToken`**: Used to:
    *   Retrieve the `maturity` timestamp in `addSeries`.
    *   Check balances in `showAllocations` and `_mintFyFrax`.
    *   Transfer tokens in `_mintFyFrax`.
    *   Redeem tokens at maturity in `_burnFyFrax`.
*   **`IPool`**: Used to:
    *   Check balances of LP tokens and underlying assets in `showAllocations` and `currentFrax`.
    *   Preview the result of selling `fyToken` in `fraxValue`.
    *   Sell `fyToken` for `FRAX` in `increaseRates`.
    *   Sell `FRAX` for `fyToken` in `decreaseRates`.
    *   Mint and burn LP tokens in `addLiquidityToAMM` and `removeLiquidityFromAMM`.
    *   Transfer LP tokens in `removeLiquidityFromAMM`.