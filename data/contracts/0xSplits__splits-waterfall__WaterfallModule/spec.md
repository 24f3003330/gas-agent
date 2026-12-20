1. Purpose of the Contract
The WaterfallModule is a composable smart contract designed to distribute a single specific asset (either ETH or a designated ERC20 token) to a predefined list of recipients in a sequential "waterfall" structure. It ensures that earlier recipients in the list are paid in full up to their specified thresholds before any funds are released to subsequent recipients, with the final recipient receiving all remaining residual funds. The contract supports both immediate "push" transfers and a "pull" mechanism where funds are held in escrow for recipients to withdraw later, providing a backup recovery path if a recipient's wallet is compromised or unable to receive funds.

2. State Storage
The contract maintains the following state variables:
- `distributedFunds`: A 128-bit unsigned integer tracking the cumulative total amount of the target token that has been successfully distributed to recipients across all previous waterfall executions.
- `fundsPendingWithdrawal`: A 128-bit unsigned integer representing the total amount of the target token currently held in escrow for recipients who have not yet withdrawn their funds via the pull mechanism.
- `pullBalances`: A mapping from recipient addresses to 256-bit unsigned integers, storing the specific amount of the target token owed to each individual recipient under the pull mechanism.

Note: The contract does not store the token address, the non-waterfall recipient address, the number of tranches, or the tranche details (recipients and thresholds) in standard storage. Instead, these values are embedded directly into the contract's bytecode as immutable arguments during the cloning process.

3. Functions and Constructor

**Constructor**
- **Description**: The constructor is empty. The contract is designed to be deployed as a minimal proxy (clone) using the `Clone` library, which means the initialization logic is handled by the cloning mechanism rather than a traditional constructor.
- **Caller**: The deployment process.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: None.

**waterfallFunds()**
- **Description**: Executes the waterfall distribution logic using the "push" method, where funds are immediately transferred to the recipients.
- **Caller**: Any address (public/external).
- **Reverts**:
    - `InvalidDistribution_TooLarge()`: Reverts if the total distributed funds after this operation exceed the maximum value of a 128-bit unsigned integer.
    - Standard ERC20/ETH transfer reverts if the contract does not have sufficient balance or if a recipient reverts the transfer.
- **State Changes**:
    - Updates `distributedFunds` to the new cumulative total.
    - Does not modify `fundsPendingWithdrawal` or `pullBalances`.
- **Events**: Emits `WaterfallFunds` with the array of recipients paid, the array of payout amounts, and the flag `0` (indicating PUSH).
- **Returns**: None.
- **Edge Cases**: If the contract balance is zero or less than the first threshold, no funds are distributed, but the function still executes and emits the event with zero payouts or minimal adjustments depending on the exact balance logic (specifically, if the ending distributed funds do not cross any new thresholds, the payout arrays may be empty or contain zeros, though the logic implies at least the residual recipient is always targeted if funds exist).

**waterfallFundsPull()**
- **Description**: Executes the waterfall distribution logic using the "pull" method. Instead of transferring funds, it credits the recipients' balances in the `pullBalances` mapping and increases the `fundsPendingWithdrawal` counter.
- **Caller**: Any address (public/external).
- **Reverts**:
    - `InvalidDistribution_TooLarge()`: Reverts if the total distributed funds after this operation exceed the maximum value of a 128-bit unsigned integer.
- **State Changes**:
    - Updates `distributedFunds` to the new cumulative total.
    - Increases `fundsPendingWithdrawal` by the total amount allocated to recipients.
    - Increases `pullBalances[recipient]` for each recipient in the active payout range.
- **Events**: Emits `WaterfallFunds` with the array of recipients credited, the array of credited amounts, and the flag `1` (indicating PULL).
- **Returns**: None.
- **Edge Cases**: This function is intended as a backup if a recipient in the "push" flow reverts or fails, allowing the waterfall to proceed by holding funds for them.

**recoverNonWaterfallFunds(address nonWaterfallToken, address recipient)**
- **Description**: Transfers the entire balance of a non-target token (or ETH) from the contract to a specified recipient. This is used to recover tokens sent to the contract by mistake.
- **Caller**: Any address (public/external).
- **Reverts**:
    - `InvalidTokenRecovery_WaterfallToken()`: Reverts if `nonWaterfallToken` is the same as the contract's designated target token.
    - `InvalidTokenRecovery_InvalidRecipient()`: Reverts if the `recipient` is not authorized. Authorization is determined as follows:
        - If the embedded `nonWaterfallRecipient` address is zero, the `recipient` must be one of the addresses defined in the waterfall tranches.
        - If the embedded `nonWaterfallRecipient` address is non-zero, the `recipient` must exactly match that address.
    - Standard ERC20/ETH transfer reverts if the transfer fails.
- **State Changes**: None (the contract does not track these balances internally).
- **Events**: Emits `RecoverNonWaterfallFunds` with the token address, the recipient address, and the amount transferred.
- **Returns**: None.
- **Edge Cases**: If `nonWaterfallToken` is `address(0)`, it treats the asset as ETH and transfers the entire ETH balance of the contract. Otherwise, it treats it as an ERC20 and transfers the entire ERC20 balance.

**withdraw(address account)**
- **Description**: Allows a recipient to withdraw their accumulated balance from the pull mechanism.
- **Caller**: Any address (public/external).
- **Reverts**:
    - Standard ERC20/ETH transfer reverts if the transfer fails.
    - Note: The code uses unchecked subtraction for `fundsPendingWithdrawal`, assuming `pullBalances[account]` is always less than or equal to `fundsPendingWithdrawal`. If this invariant is broken, it could lead to underflow (though Solidity 0.8+ would revert on underflow in checked contexts, this specific line is unchecked, so it might wrap, but the subsequent transfer would likely fail or be incorrect if the state is inconsistent). However, logically, it should not revert due to underflow if the state is consistent.
- **State Changes**:
    - Decreases `fundsPendingWithdrawal` by the amount being withdrawn.
    - Sets `pullBalances[account]` to zero.
- **Events**: Emits `Withdrawal` with the `account` address and the `amount` withdrawn.
- **Returns**: None.
- **Edge Cases**: If `account` has a zero balance, the function will attempt to transfer zero, which is a no-op for ETH/ERC20, and will emit an event with amount 0.

**getTranches()**
- **Description**: Decodes the embedded immutable data to return the list of waterfall recipients and their corresponding absolute payment thresholds.
- **Caller**: Any address (public/pure).
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**:
    - `recipients`: An array of addresses representing the waterfall recipients in order.
    - `thresholds`: An array of 256-bit unsigned integers representing the cumulative absolute thresholds for each recipient (except the last one, which is implicit as the residual).
- **Edge Cases**: The length of the `thresholds` array is one less than the length of the `recipients` array. The last recipient in the `recipients` array is the residual recipient and does not have a corresponding threshold in the `thresholds` array.

**getPullBalance(address account)**
- **Description**: Returns the current pending withdrawal balance for a specific account.
- **Caller**: Any address (external/view).
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The 256-bit unsigned integer balance for the specified `account`.

**token()**
- **Description**: Returns the address of the target token for the waterfall.
- **Caller**: Any address (public/pure).
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The address of the ERC20 token, or `address(0)` if the target is ETH.

**nonWaterfallRecipient()**
- **Description**: Returns the designated address for recovering non-target tokens.
- **Caller**: Any address (public/pure).
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The address of the recovery recipient, or `address(0)` if recovery is restricted to waterfall recipients.

**numTranches()**
- **Description**: Returns the number of waterfall tranches (recipients).
- **Caller**: Internal (not directly callable externally, but used internally).
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The 256-bit unsigned integer count of tranches.

4. Math Details
- **Rounding**: No rounding is performed. All calculations are exact integer arithmetic.
- **Overflow/Underflow**:
    - The contract uses `uint128` for `distributedFunds` and `fundsPendingWithdrawal`. If the total distributed funds exceed $2^{128} - 1$, the `waterfallFunds` functions will revert with `InvalidDistribution_TooLarge()`.
    - The `withdraw` function uses unchecked subtraction for `fundsPendingWithdrawal`. This relies on the invariant that `pullBalances[account]` is always $\le$ `fundsPendingWithdrawal`.
    - The calculation of `_endingDistributedFunds` in `_waterfallFunds` involves subtracting `fundsPendingWithdrawal` from `distributedFunds` and adding the current contract balance. This is done in `uint256` to prevent intermediate underflow, then checked against `uint128` max.
- **Fees**: No fees are taken by the contract. The full amount is distributed to recipients.
- **Decimals**: The contract does not handle decimals internally. It assumes the token's native decimal representation. If the token has very large decimals, the `uint128` limit on `distributedFunds` may be reached sooner, causing reverts.
- **Thresholds**: Thresholds are absolute cumulative amounts. For example, if Recipient A has a threshold of 100 and Recipient B has a threshold of 200, Recipient A is paid up to 100, and Recipient B is paid the amount between 100 and 200 (i.e., 100), and the residual recipient gets everything above 200.

5. Interactions with Other Contracts
- **ERC20**: The contract interacts with the target ERC20 token (if not ETH) by calling `balanceOf` to check the current balance and `transfer` to send funds to recipients. It uses `SafeTransferLib` to ensure safe transfers.
- **ETH**: If the target token is ETH (`address(0)`), the contract uses `safeTransferETH` to send funds. It also accepts ETH via the `receive` function (embedded in clone bytecode) and emits `ReceiveETH`.
- **Clone Library**: The contract inherits from `Clone` to support minimal proxy deployment. The immutable arguments (token, nonWaterfallRecipient, numTranches, tranches) are embedded in the bytecode and accessed via low-level bytecode manipulation functions (`_getArgAddress`, `_getArgUint64`, `_getArgUint256`).
- **SafeTransferLib**: Used for all external token/ETH transfers to ensure that reverts from the recipient are properly propagated and that ETH transfers are safe.