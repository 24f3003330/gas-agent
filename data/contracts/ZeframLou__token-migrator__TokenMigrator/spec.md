1. Purpose of the Contract
The TokenMigrator contract facilitates the migration of balances from a deprecated ERC20 token (the "old token") to a new ERC20 token (the "new token"). It acts as an intermediary that holds the old tokens and triggers the issuance of new tokens via a specific interface on the new token contract. Additionally, it supports an optional "lock-and-unlock" mechanism where old tokens are held in escrow for a defined period before being returned to the user, a feature designed to satisfy specific legal or tax structuring requirements.

2. State
The contract maintains a single piece of mutable state:
- A mapping that associates user addresses with the amount of old tokens currently locked in the contract on their behalf. This mapping is only utilized if the contract is configured with a non-zero unlock timestamp.

The contract also holds immutable configuration parameters, which are not stored in standard storage slots but are embedded in the contract's bytecode (via the Clone pattern). These parameters are:
- The address of the old token.
- The address of the new token.
- The unlock timestamp (a 64-bit unsigned integer).

3. Functions

Constructor
- The contract does not have a traditional constructor that initializes storage variables. Instead, it relies on the Clone library pattern. The "constructor" arguments (old token address, new token address, and unlock timestamp) are passed during the deployment of the clone and are read from the bytecode at runtime. No state is written to storage during initialization.

migrate(uint256 oldTokenAmount, address recipient)
- Description: This function allows a user to exchange a specified amount of old tokens for new tokens. The old tokens are transferred from the caller to the TokenMigrator contract. The new tokens are issued directly to the specified recipient. If an unlock timestamp is configured, the amount of old tokens is recorded as locked for the recipient.
- Caller: Any external account or contract.
- Revert Conditions:
    - If the unlock timestamp is non-zero and the current block timestamp is greater than or equal to the unlock timestamp, the function reverts with the custom error `Error_AfterUnlockTimestamp`. This prevents migration after the unlock period has ended to avoid infinite migration loops.
    - Implicit reverts may occur if the caller does not have sufficient balance or allowance for the old token (handled by the safe transfer library).
- State Changes:
    - If the unlock timestamp is non-zero, the value in the `lockedOldTokenBalance` mapping for the `recipient` address is increased by `oldTokenAmount`. This addition is performed in an unchecked context, meaning it will not revert on overflow.
- Events: No events are emitted by this function.
- Return Values: Returns the amount of new tokens received, as determined by the new token contract's `migrate` function.
- Edge Cases:
    - If `oldTokenAmount` is zero, the function returns zero immediately without performing any transfers or state changes.
    - The `recipient` address determines who receives the new tokens and who is credited with the locked old token balance. The caller (`msg.sender`) does not necessarily receive the new tokens if `recipient` is different.

unlock(address recipient)
- Description: This function allows a user to retrieve old tokens that were previously locked during a migration. It can only be called after the configured unlock timestamp has passed.
- Caller: Any external account or contract.
- Revert Conditions:
    - If the unlock timestamp is zero (meaning locking is disabled) OR if the current block timestamp is less than the unlock timestamp, the function reverts with the custom error `Error_BeforeUnlockTimestamp`.
- State Changes:
    - The value in the `lockedOldTokenBalance` mapping for the caller (`msg.sender`) is read.
    - If the locked balance is non-zero, it is set to zero (deleted) for the caller.
- Events: No events are emitted by this function.
- Return Values: Returns the amount of old tokens unlocked.
- Edge Cases:
    - If the caller has no locked balance (value is zero), the function returns zero without transferring any tokens.
    - The `recipient` parameter specifies the address that receives the unlocked old tokens. This allows a user to unlock tokens to a different address than their own, although the locked balance is always deducted from the caller's record.

4. Math Details
- Rounding: The contract does not perform any rounding calculations itself. The exchange rate and any rounding logic are entirely delegated to the `migrate` function of the new token contract.
- Overflow: The addition to the `lockedOldTokenBalance` mapping is performed in an unchecked block. This means that if the sum of the existing locked balance and the new `oldTokenAmount` exceeds the maximum value of a 256-bit unsigned integer, the value will wrap around. The specification notes that this is acceptable because ERC20 total supplies are bounded by 256 bits, making such an overflow practically impossible in normal operation.
- Fees: The contract does not deduct any fees. Any fees associated with the migration are handled by the new token contract.
- Decimals: The contract assumes that the old and new tokens have compatible decimal representations or that the new token's `migrate` function handles the conversion. The contract passes the raw `oldTokenAmount` to the new token contract without adjusting for decimals.

5. Interactions with Other Contracts
- Old Token (ERC20): The contract calls the `transferFrom` function on the old token to pull tokens from the caller. It also calls the `transfer` function on the old token to send unlocked tokens to the recipient. It uses a safe transfer library to ensure that the return values of these ERC20 calls are checked, preventing issues with non-standard ERC20 implementations that do not return a boolean.
- New Token (IERC20Migrateable): The contract calls the `migrate` function on the new token contract. This function is expected to accept the amount of old tokens and the recipient address, and it is responsible for minting or transferring the corresponding amount of new tokens to the recipient. The return value of this call is used as the return value for the `migrate` function in the TokenMigrator.