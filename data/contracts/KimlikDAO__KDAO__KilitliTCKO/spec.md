1. Purpose of the Contract
The contract serves as a non-transferable wrapper for locked TCKO tokens, representing a specific distribution stage where tokens are held in escrow until a predefined maturity condition is met. It allows the primary TCKO contract to mint locked tokens to users, which automatically convert into standard TCKO tokens once the global distribution stage reaches a specific threshold. The contract is designed to be self-destructing after all tokens have been unlocked, ensuring no residual value remains in the contract address.

2. State
The contract maintains the following state variables:
- `totalSupply`: A 256-bit unsigned integer representing the total amount of locked tokens currently held by the contract.
- `balances`: A mapping from user addresses to an array of two 128-bit unsigned integers. The first element (index 0) tracks the balance of tokens locked for the "Even" distribution stage, and the second element (index 1) tracks the balance of tokens locked for the "Odd" distribution stage (specifically Presale2).
- `accounts0`: A dynamic array of addresses representing users who hold a non-zero balance in the "Even" (index 0) bucket.
- `accounts1`: A dynamic array of addresses representing users who hold a non-zero balance in the "Odd" (index 1) bucket.

3. Functions and Constructor

**Constructor**
There is no explicit constructor defined in the code. The contract is deployed with default zero values for all state variables.

**`name()`**
- **Description**: Returns the human-readable name of the token.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The string "KimlikDAO Kilitli Tokeni".

**`symbol()`**
- **Description**: Returns the ticker symbol of the token.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The string "TCKO-k".

**`decimals()`**
- **Description**: Returns the number of decimal places for the token.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The integer 6.

**`balanceOf(address account)`**
- **Description**: Returns the total locked balance for a specific account, summing both the "Even" and "Odd" buckets.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The sum of `balances[account][0]` and `balances[account][1]`.
- **Edge Cases**: Uses unchecked arithmetic for the addition, assuming the sum will not overflow a 256-bit integer (which is guaranteed by the 128-bit storage limits).

**`transfer(address to, uint256 amount)`**
- **Description**: Attempts to transfer locked tokens. Since locked tokens are not transferable between users, this function only supports a specific "unlock" action.
- **Access**: Public.
- **Reverts**: None (it returns a boolean instead of reverting).
- **State Changes**: If `to` is the contract address, it triggers the `unlock` logic for the caller (`msg.sender`).
- **Events**: Emits `Transfer` if the unlock is successful.
- **Returns**: Returns `true` if the unlock was successful (i.e., `to` was the contract address and the caller had a matured balance). Returns `false` in all other cases (including if `to` is not the contract address, or if the caller has no matured balance).
- **Edge Cases**: The `amount` parameter is ignored. The function does not check if the caller has sufficient balance before attempting the unlock; the `unlock` function handles the zero-balance case by returning false.

**`transferFrom(address from, address to, uint256 amount)`**
- **Description**: Placeholder for ERC20 interface compatibility.
- **Access**: Public.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: Always returns `false`.

**`allowance(address owner, address spender)`**
- **Description**: Placeholder for ERC20 interface compatibility.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: Always returns 0.

**`approve(address spender, uint256 amount)`**
- **Description**: Placeholder for ERC20 interface compatibility.
- **Access**: Public.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: Always returns `false`.

**`mint(address account, uint256 amount, DistroStage stage)`**
- **Description**: Mints new locked tokens to a specific account. The `stage` parameter determines which bucket (Even or Odd) the tokens are assigned to.
- **Access**: External.
- **Reverts**: Reverts if `msg.sender` is not equal to the constant `TCKO_ADDR`.
- **State Changes**:
    - If the integer value of `stage` is even: Appends `account` to `accounts0` and adds `amount` to `balances[account][0]`.
    - If the integer value of `stage` is odd: Appends `account` to `accounts1` and adds `amount` to `balances[account][1]`.
    - Increments `totalSupply` by `amount`.
- **Events**: Emits `Transfer` with arguments `(address(this), account, amount)`.
- **Returns**: None.
- **Edge Cases**: Uses unchecked arithmetic for the balance addition and total supply increment. The `amount` is cast to `uint128` for storage, implying that individual bucket balances must not exceed the maximum value of a 128-bit integer.

**`unlock(address account)`**
- **Description**: Unlocks matured tokens for a specific account and transfers them to the primary TCKO contract.
- **Access**: Public.
- **Reverts**: None (returns a boolean).
- **State Changes**:
    - Checks the current `distroStage` from the TCKO contract.
    - If the stage is `DAOSaleEnd` or higher, but not `FinalMint`: Clears `balances[account][0]` and adds the cleared amount to a local `locked` variable.
    - If the stage is `Presale2Unlock` or higher: Clears `balances[account][1]` and adds the cleared amount to the local `locked` variable.
    - If `locked` is greater than 0: Decrements `totalSupply` by `locked` and calls `transfer` on the TCKO contract to send `locked` tokens to `account`.
- **Events**: Emits `Transfer` with arguments `(account, address(this), locked)` if `locked` is greater than 0.
- **Returns**: Returns `true` if any tokens were unlocked, otherwise `false`.
- **Edge Cases**: Uses unchecked arithmetic for subtraction from `totalSupply`. The function relies on the external TCKO contract to handle the actual token transfer.

**`unlockAllEven()`**
- **Description**: Unlocks all matured "Even" bucket tokens for all users in the `accounts0` list.
- **Access**: External.
- **Reverts**: Reverts with the string "TCKO-k: Not matured" if the current `distroStage` is less than `DAOSaleEnd` or equal to `FinalMint`.
- **State Changes**:
    - Iterates through the `accounts0` array.
    - For each account, if `balances[account][0]` is greater than 0, it clears the balance, accumulates the total unlocked amount, and transfers the tokens to the user via the TCKO contract.
    - Decrements `totalSupply` by the total accumulated unlocked amount.
- **Events**: Emits `Transfer` with arguments `(account, address(this), locked)` for each user who had a non-zero balance.
- **Returns**: None.
- **Edge Cases**: Uses unchecked arithmetic for the loop counter and total supply subtraction. The function is designed to be called by the `DEV_KASASI` (implied by the comment, though not explicitly restricted in code, but the comment says "triggered by DEV_KASASI"). *Correction*: The code does not restrict `msg.sender` for this function, but the comment implies it is intended for the DAO. However, strictly based on the code, anyone can call it if the stage condition is met.

**`unlockAllOdd()`**
- **Description**: Unlocks all matured "Odd" bucket tokens for all users in the `accounts1` list.
- **Access**: External.
- **Reverts**: Reverts with the string "TCKO-k: Not matured" if the current `distroStage` is less than `Presale2Unlock`.
- **State Changes**:
    - Iterates through the `accounts1` array.
    - For each account, if `balances[account][1]` is greater than 0, it clears the balance, accumulates the total unlocked amount, and transfers the tokens to the user via the TCKO contract.
    - Decrements `totalSupply` by the total accumulated unlocked amount.
- **Events**: Emits `Transfer` with arguments `(account, address(this), locked)` for each user who had a non-zero balance.
- **Returns**: None.
- **Edge Cases**: Uses unchecked arithmetic for the loop counter and total supply subtraction.

**`selfDestruct()`**
- **Description**: Destroys the contract and sends any remaining ETH to the `DAO_KASASI` address.
- **Access**: External.
- **Reverts**:
    - Reverts if `msg.sender` is not equal to `DEV_KASASI`.
    - Reverts if the current `distroStage` is not equal to `FinalUnlock`.
    - Reverts if `totalSupply` is not equal to 0.
- **State Changes**: Destroys the contract.
- **Events**: None.
- **Returns**: None.
- **Edge Cases**: This function is irreversible.

**`rescueToken(IERC20 token)`**
- **Description**: Transfers any ERC20 tokens accidentally sent to this contract to the `DAO_KASASI` address.
- **Access**: External.
- **Reverts**:
    - Reverts if `msg.sender` is not equal to `DEV_KASASI`.
    - Reverts if the `token` address is equal to `TCKO_ADDR` (to prevent interfering with the main token invariant).
- **State Changes**: Calls `transfer` on the specified `token` contract to move the entire balance of that token held by this contract to `DAO_KASASI`.
- **Events**: None (events are emitted by the external token contract).
- **Returns**: None.
- **Edge Cases**: The function assumes the `token` contract implements the standard ERC20 `transfer` and `balanceOf` functions.

4. Math Details
- **Rounding**: No rounding is performed; all operations are exact integer additions and subtractions.
- **Overflow**: The contract uses `unchecked` blocks for all arithmetic operations involving balances and total supply. This assumes that the values will not overflow or underflow. Specifically:
    - `balances` are stored as `uint128`, so individual bucket balances cannot exceed $2^{128}-1$.
    - `totalSupply` is `uint256`, so the total supply cannot exceed $2^{256}-1$.
    - The `mint` function casts `amount` to `uint128`, so the `amount` parameter must be less than $2^{128}$.
- **Fees**: No fees are taken by this contract.
- **Decimals**: The token uses 6 decimals, consistent with the underlying TCKO token.

5. Interactions with Other Contracts
- **TCKO Contract (`TCKO_ADDR`)**:
    - The `mint` function is restricted to be called only by the TCKO contract.
    - The `unlock`, `unlockAllEven`, and `unlockAllOdd` functions call `distroStage()` on the TCKO contract to determine if tokens are matured.
    - These unlock functions also call `transfer` on the TCKO contract to send the unlocked tokens to the users.
- **DEV_KASASI**:
    - The `selfDestruct` and `rescueToken` functions are restricted to be called only by the `DEV_KASASI` address.
- **DAO_KASASI**:
    - The `selfDestruct` function sends any remaining ETH to `DAO_KASASI`.
    - The `rescueToken` function transfers rescued ERC20 tokens to `DAO_KASASI`.
- **External ERC20 Tokens**:
    - The `rescueToken` function interacts with arbitrary ERC20 tokens to transfer their balances to `DAO_KASASI`.