1. Purpose of the Contract
The `KilitliTCKO` contract serves as a non-transferable, locked wrapper for the `TCKO` token, representing tokens that are not yet available for circulation. It holds `TCKO` tokens on behalf of users and automatically converts them back into standard `TCKO` tokens when specific distribution milestones are reached. The contract is designed to be self-destructing once all locked tokens have been unlocked, ensuring no residual value remains in the contract.

2. State Variables
The contract maintains the following state:
- `totalSupply`: A 256-bit unsigned integer representing the total amount of locked tokens currently held by the contract.
- `balances`: A mapping from an account address to an array of two 128-bit unsigned integers. The first element (index 0) tracks the balance of tokens locked for the "Even" distribution stage, and the second element (index 1) tracks the balance of tokens locked for the "Odd" (Presale2) distribution stage.
- `accounts0`: An array of addresses representing all accounts that have received tokens in the "Even" distribution stage. This list is used to iterate over accounts during bulk unlocking.
- `accounts1`: An array of addresses representing all accounts that have received tokens in the "Odd" (Presale2) distribution stage. This list is used to iterate over accounts during bulk unlocking.

3. Functions

**Constructor**
There is no explicit constructor defined in the provided code. The contract is deployed with default zero values for all state variables.

**`name()`**
- **Description**: Returns the human-readable name of the token.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: The string "KimlikDAO Kilitli Tokeni".

**`symbol()`**
- **Description**: Returns the ticker symbol of the token.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: The string "TCKO-k".

**`decimals()`**
- **Description**: Returns the number of decimal places for the token.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: The integer 6.

**`balanceOf(address account)`**
- **Description**: Returns the total locked balance for a specific account.
- **Access**: Public, view.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: The sum of the account's balance at index 0 and index 1. The addition is performed in an unchecked context, meaning it will not revert on overflow, though logically the sum should not exceed the maximum uint256 value given the 128-bit storage limits.

**`transfer(address to, uint256 amount)`**
- **Description**: Attempts to transfer locked tokens. Since the token is non-transferable, this function only acts as a trigger for unlocking if the recipient is the contract itself.
- **Access**: Public.
- **Reverts**: None.
- **State Changes**: If `to` is the contract address, it calls the internal `unlock` function for the caller (`msg.sender`).
- **Events**: Emits `Transfer` if the internal `unlock` function succeeds.
- **Return**: Returns `true` if the recipient is the contract address (indicating an unlock attempt was made, regardless of whether tokens were actually unlocked). Returns `false` for any other recipient.
- **Edge Cases**: If `to` is the contract address but the caller has no unlockable tokens, the function returns `true` but no state change occurs regarding balances (though the `unlock` function is still executed).

**`transferFrom(address from, address to, uint256 amount)`**
- **Description**: Standard ERC20 transfer from function.
- **Access**: Public, pure.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: Always returns `false`.

**`allowance(address owner, address spender)`**
- **Description**: Standard ERC20 allowance function.
- **Access**: Public, pure.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: Always returns 0.

**`approve(address spender, uint256 amount)`**
- **Description**: Standard ERC20 approve function.
- **Access**: Public, pure.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Return**: Always returns `false`.

**`mint(address account, uint256 amount, DistroStage stage)`**
- **Description**: Mints new locked tokens to an account. This function is intended to be called by the `TCKO` contract to lock tokens.
- **Access**: External.
- **Reverts**: Reverts if `msg.sender` is not equal to the constant `TCKO_ADDR`.
- **State Changes**:
    - Determines the bucket (0 or 1) based on the least significant bit of the `stage` parameter. If `stage` is even (LSB is 0), it uses bucket 0; if odd (LSB is 1), it uses bucket 1.
    - Appends the `account` to the corresponding array (`accounts0` or `accounts1`). Note: The account is appended every time this function is called, even if the account already exists in the array.
    - Increments the balance for the account in the selected bucket by `amount`. The addition is unchecked.
    - Increments `totalSupply` by `amount`. The addition is unchecked.
- **Events**: Emits `Transfer` with arguments `(address(this), account, amount)`.
- **Return**: None.
- **Edge Cases**: If `amount` is 0, the account is still appended to the array, and the balance is incremented by 0.

**`unlock(address account)`**
- **Description**: Unlocks tokens for a specific account if the current distribution stage allows it.
- **Access**: Public.
- **Reverts**: None.
- **State Changes**:
    - Retrieves the current `DistroStage` from the `TCKO` contract.
    - If the stage is `DAOSaleEnd` or later, but not `FinalMint`, it unlocks the balance in bucket 0.
    - If the stage is `Presale2Unlock` or later, it unlocks the balance in bucket 1.
    - For each unlocked bucket, it sets the balance to 0, accumulates the unlocked amount, decrements `totalSupply` by the total unlocked amount, and transfers the equivalent amount of `TCKO` tokens from this contract to the `account`.
- **Events**: Emits `Transfer` with arguments `(account, address(this), locked)` if any tokens are unlocked.
- **Return**: Returns `true` if any tokens were unlocked, `false` otherwise.
- **Edge Cases**: If the stage does not meet the criteria for either bucket, no state changes occur, and it returns `false`.

**`unlockAllEven()`**
- **Description**: Unlocks all tokens in bucket 0 (Even stage) for all accounts in `accounts0`.
- **Access**: External.
- **Reverts**: Reverts with the string "TCKO-k: Not matured" if the current `DistroStage` is less than `DAOSaleEnd` or equal to `FinalMint`.
- **State Changes**:
    - Iterates through the `accounts0` array.
    - For each account, if the balance in bucket 0 is greater than 0, it sets the balance to 0, accumulates the amount, and transfers the equivalent `TCKO` tokens to the account.
    - After the loop, decrements `totalSupply` by the total amount unlocked.
- **Events**: Emits `Transfer` with arguments `(account, address(this), locked)` for each account that has a non-zero balance.
- **Return**: None.
- **Edge Cases**: If an account appears multiple times in `accounts0`, the balance is checked and cleared on the first occurrence. Subsequent occurrences will find a zero balance and skip the transfer.

**`unlockAllOdd()`**
- **Description**: Unlocks all tokens in bucket 1 (Odd/Presale2 stage) for all accounts in `accounts1`.
- **Access**: External.
- **Reverts**: Reverts with the string "TCKO-k: Not matured" if the current `DistroStage` is less than `Presale2Unlock`.
- **State Changes**:
    - Iterates through the `accounts1` array.
    - For each account, if the balance in bucket 1 is greater than 0, it sets the balance to 0, accumulates the amount, and transfers the equivalent `TCKO` tokens to the account.
    - After the loop, decrements `totalSupply` by the total amount unlocked.
- **Events**: Emits `Transfer` with arguments `(account, address(this), locked)` for each account that has a non-zero balance.
- **Return**: None.
- **Edge Cases**: Similar to `unlockAllEven`, duplicate accounts in the array are handled by checking the current balance, which will be zero after the first unlock.

**`selfDestruct()`**
- **Description**: Destroys the contract and sends any remaining ETH to the `DAO_KASASI` address.
- **Access**: External.
- **Reverts**:
    - Reverts if `msg.sender` is not equal to the constant `DEV_KASASI`.
    - Reverts if the current `DistroStage` is not equal to `FinalUnlock`.
    - Reverts if `totalSupply` is not equal to 0.
- **State Changes**: The contract is destroyed.
- **Events**: None.
- **Return**: None.
- **Edge Cases**: This function should only be called after all tokens have been unlocked.

**`rescueToken(IERC20 token)`**
- **Description**: Transfers any ERC20 tokens accidentally sent to this contract to the `DAO_KASASI` address.
- **Access**: External.
- **Reverts**:
    - Reverts if `msg.sender` is not equal to the constant `DEV_KASASI`.
    - Reverts if the `token` address is equal to `TCKO_ADDR`.
- **State Changes**: Transfers the entire balance of the specified `token` from this contract to `DAO_KASASI`.
- **Events**: None (emitted by the external token contract).
- **Return**: None.
- **Edge Cases**: If the contract holds no balance of the specified token, the transfer will send 0 tokens.

4. Math Details
- **Rounding**: No rounding is performed. All amounts are handled as integers.
- **Overflow**: All arithmetic operations involving balance updates and `totalSupply` adjustments are performed in unchecked contexts. This means the contract relies on the logic that balances will not exceed the maximum value of `uint128` for individual buckets and `uint256` for the total supply. The `balanceOf` function also uses unchecked addition, assuming the sum of two `uint128` values will not overflow `uint256`.
- **Fees**: No fees are taken by the contract.
- **Decimals**: The token uses 6 decimal places.

5. Interactions with Other Contracts
- **`TCKO` Contract (`TCKO_ADDR`)**:
    - The `KilitliTCKO` contract expects to hold `TCKO` tokens.
    - It calls `distroStage()` on the `TCKO` contract to determine the current distribution stage.
    - It calls `transfer(account, locked)` on the `TCKO` contract to send unlocked tokens to users.
    - The `TCKO` contract is expected to call `mint` on `KilitliTCKO` to lock tokens.
- **`DEV_KASASI` Address**:
    - This address is authorized to call `selfDestruct` and `rescueToken`.
- **`DAO_KASASI` Address**:
    - This address receives the ETH from `selfDestruct` and any rescued ERC20 tokens from `rescueToken`.