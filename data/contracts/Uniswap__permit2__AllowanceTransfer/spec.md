1. Purpose of the Contract
The `AllowanceTransfer` contract serves as a gas-efficient, off-chain signature-based allowance manager for ERC20 tokens. It allows users to approve spenders for specific token amounts with expiration times and nonces, enabling third parties to execute token transfers on behalf of the user without the user paying for the transfer transaction. It supports both single and batched approvals via EIP-712 typed data signatures and provides mechanisms to revoke allowances or invalidate nonces to prevent replay attacks.

2. State
The contract maintains a single primary state variable: a nested mapping that tracks allowance details for each combination of token owner, token address, and spender address.
- **Allowance Mapping**: For every unique triplet of (Owner, Token, Spender), the contract stores a packed data structure containing:
    - **Amount**: The remaining allowance amount (160 bits).
    - **Expiration**: A timestamp indicating when the allowance expires (48 bits).
    - **Nonce**: A counter used to prevent replay attacks for signature-based approvals (48 bits).

3. Functions and Constructor

**Constructor**
- **Behavior**: Initializes the EIP-712 domain separator.
- **Caller**: Deployer.
- **Reverts**: None.
- **State Changes**: Sets the internal domain separator hash based on the contract name, version, chain ID, and contract address.
- **Events**: None.
- **Returns**: None.

**approve(address token, address spender, uint160 amount, uint48 expiration)**
- **Behavior**: Sets a new allowance for the caller (owner) for a specific token and spender. This overwrites any previous allowance for that specific triplet.
- **Caller**: Any address (the owner).
- **Reverts**: None.
- **State Changes**: Updates the stored allowance for `msg.sender`, `token`, and `spender` to the new `amount` and `expiration`. The nonce is not modified by this function.
- **Events**: Emits `Approval(owner, token, spender, amount, expiration)`.
- **Returns**: None.
- **Edge Cases**: If the new expiration is in the past, the allowance is immediately invalid for transfers, but the state is still updated.

**permit(address owner, PermitSingle memory permitSingle, bytes calldata signature)**
- **Behavior**: Processes a single off-chain signature to update an allowance.
- **Caller**: Any address (typically the spender or a relayer).
- **Reverts**:
    - `SignatureExpired(permitSingle.sigDeadline)`: If the current block timestamp is greater than the signature deadline.
    - `InvalidNonce()`: If the nonce in the signed data does not match the current stored nonce for the owner/token/spender triplet.
    - Custom error from `SignatureVerification` (e.g., `InvalidSignature`): If the signature does not verify against the `owner` address using the EIP-712 hash.
- **State Changes**: If valid, updates the allowance amount, expiration, and increments the nonce by 1 for the specified owner, token, and spender.
- **Events**: Emits `Permit(owner, token, spender, amount, expiration, nonce)`.
- **Returns**: None.
- **Edge Cases**: The `owner` parameter must match the signer of the signature. The nonce in the signed data must be exactly equal to the current stored nonce.

**permit(address owner, PermitBatch memory permitBatch, bytes calldata signature)**
- **Behavior**: Processes a batch of off-chain signatures to update multiple allowances for the same owner and spender.
- **Caller**: Any address.
- **Reverts**:
    - `SignatureExpired(permitBatch.sigDeadline)`: If the current block timestamp is greater than the signature deadline.
    - `InvalidNonce()`: If any nonce in the batch does not match the current stored nonce at the time of processing.
    - Custom error from `SignatureVerification`: If the signature does not verify against the `owner` address.
- **State Changes**: Iterates through the `details` array. For each detail, it updates the allowance amount, expiration, and increments the nonce by 1.
- **Events**: Emits `Permit(owner, token, spender, amount, expiration, nonce)` for each item in the batch.
- **Returns**: None.
- **Edge Cases**: The entire batch reverts if any single item fails nonce validation or if the signature is invalid. The nonces in the batch must be sequential relative to the current state (i.e., the first item must have the current nonce, the second must have current nonce + 1, etc.).

**transferFrom(address from, address to, uint160 amount, address token)**
- **Behavior**: Transfers a specific amount of a token from `from` to `to` using the allowance stored for `msg.sender` (the spender).
- **Caller**: The spender (the address holding the allowance).
- **Reverts**:
    - `AllowanceExpired(allowed.expiration)`: If the current block timestamp is greater than the stored expiration time for this allowance.
    - `InsufficientAllowance(maxAmount)`: If the requested `amount` exceeds the remaining stored allowance (unless the allowance is infinite).
    - Reverts from the ERC20 token contract if the transfer fails (e.g., insufficient balance, token not ERC20).
- **State Changes**: Decrements the stored allowance amount by the transferred `amount` (unless the allowance was infinite).
- **Events**: None emitted by this contract (the ERC20 token may emit `Transfer`).
- **Returns**: None.
- **Edge Cases**: If the stored allowance amount is `type(uint160).max` (infinite), the allowance is not decremented. The `from` address must have sufficient token balance.

**transferFrom(AllowanceTransferDetails[] calldata transferDetails)**
- **Behavior**: Executes a batch of token transfers using stored allowances.
- **Caller**: The spender.
- **Reverts**:
    - `AllowanceExpired(allowed.expiration)`: If any allowance in the batch is expired.
    - `InsufficientAllowance(maxAmount)`: If any transfer amount exceeds the remaining allowance.
    - Reverts from the ERC20 token contract for any individual transfer failure.
- **State Changes**: For each detail in the array, decrements the stored allowance amount by the transferred amount (unless infinite).
- **Events**: None emitted by this contract.
- **Returns**: None.
- **Edge Cases**: The entire batch reverts if any single transfer fails.

**lockdown(TokenSpenderPair[] calldata approvals)**
- **Behavior**: Revokes allowances for a list of token/spender pairs for the caller.
- **Caller**: The owner.
- **Reverts**: None.
- **State Changes**: Sets the stored allowance amount to 0 for each (token, spender) pair for `msg.sender`. The expiration and nonce remain unchanged.
- **Events**: Emits `Lockdown(owner, token, spender)` for each pair.
- **Returns**: None.
- **Edge Cases**: If the allowance was already 0, it remains 0. This does not affect the nonce, so future permits with the current nonce are still valid if signed correctly, but the amount will be 0 unless re-approved.

**invalidateNonces(address token, address spender, uint48 newNonce)**
- **Behavior**: Increases the nonce for a specific token/spender pair to invalidate any pending signatures with lower nonces.
- **Caller**: The owner.
- **Reverts**:
    - `InvalidNonce()`: If `newNonce` is less than or equal to the current stored nonce.
    - `ExcessiveInvalidation()`: If the difference between `newNonce` and the current nonce is greater than `type(uint16).max` (65535).
- **State Changes**: Updates the stored nonce to `newNonce`. The amount and expiration remain unchanged.
- **Events**: Emits `NonceInvalidation(owner, token, spender, newNonce, oldNonce)`.
- **Returns**: None.
- **Edge Cases**: This function allows skipping nonces, but limits the jump to prevent excessive gas usage or potential overflow issues in nonce handling.

4. Math Details
- **Rounding**: No rounding is performed. All amounts are exact integers.
- **Overflow/Underflow**:
    - Solidity 0.8.17 default checks are used for most operations.
    - `unchecked` blocks are used in loops and specific subtractions where overflow/underflow is logically impossible or handled by prior checks.
    - In `_transfer`, if the allowance is not infinite, the code checks `amount > maxAmount` before subtracting, preventing underflow.
    - In `invalidateNonces`, the code checks `newNonce <= oldNonce` before calculating the delta, preventing underflow.
- **Fees**: No fees are charged by this contract.
- **Decimals**: The contract does not handle decimals directly. It relies on the ERC20 token's `transferFrom` to handle the actual token transfer. The `amount` parameter is a raw integer representing the token's smallest unit.

5. Interactions with Other Contracts
- **ERC20 Tokens**: The contract calls `safeTransferFrom` on the specified ERC20 token contract to execute the actual token transfer. It assumes the token is a standard ERC20 that supports `transferFrom`.
- **SignatureVerification Library**: Used to verify EIP-712 signatures. It recovers the signer address from the signature and compares it to the expected `owner`.
- **PermitHash Library**: Used to compute the EIP-712 hash for `PermitSingle` and `PermitBatch` structures.
- **EIP712 Contract**: Provides the domain separator and `_hashTypedData` function to create the final hash for signature verification.
- **Allowance Library**: Provides helper functions to pack and unpack the `PackedAllowance` struct, and to update the amount, expiration, and nonce fields.