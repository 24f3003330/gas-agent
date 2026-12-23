1. Purpose of the Contract
The `MultiToken` library provides a unified interface for interacting with heterogeneous token standards, specifically ERC20, ERC721, ERC1155, and CryptoKitties. It abstracts the differences in function signatures and data structures between these standards, allowing other contracts to perform transfers, approvals, balance checks, and permit operations using a single, consistent set of functions. This library does not hold state itself but acts as a helper for contracts that manage multiple token types.

2. State
The library does not store any persistent state. It contains no state variables. All data required for operations is passed via function arguments, primarily using the `Asset` struct.

3. Functions and Modifiers

**Struct: Asset**
*   **category**: An enum value indicating the token standard (ERC20, ERC721, ERC1155, or CryptoKitties).
*   **assetAddress**: The address of the token contract.
*   **id**: The token ID for NFTs (ERC721, ERC1155, CryptoKitties). Must be 0 for ERC20.
*   **amount**: The quantity of tokens. For ERC20 and ERC1155, this is the balance amount. For ERC721 and CryptoKitties, this must be 1 (representing a single unique item).

**Function: transferAssetFrom**
*   **Visibility**: Internal.
*   **Parameters**: `asset` (Asset struct), `source` (address), `dest` (address).
*   **Description**: Transfers an asset from `source` to `dest`.
*   **Behavior**:
    *   If `asset.category` is ERC20:
        *   If `source` is the address of the calling contract, it calls `transfer(dest, asset.amount)` on the ERC20 contract.
        *   Otherwise, it calls `transferFrom(source, dest, asset.amount)` on the ERC20 contract.
        *   Reverts with "MultiToken: ERC20 transfer failed" if the external call returns false.
    *   If `asset.category` is ERC721:
        *   Calls `transferFrom(source, dest, asset.id)` on the ERC721 contract.
    *   If `asset.category` is ERC1155:
        *   Calls `safeTransferFrom(source, dest, asset.id, amount, "")` on the ERC1155 contract. The amount used is `asset.amount` if it is non-zero, otherwise 1.
    *   If `asset.category` is CryptoKitties:
        *   Calls `transferFrom(source, dest, asset.id)` on the CryptoKitties contract.
    *   Otherwise: Reverts with "MultiToken: Unsupported category".
*   **State Changes**: Modifies the token balances/ownership on the external token contracts.
*   **Events**: None emitted by this library.
*   **Return Values**: None.

**Function: safeTransferAssetFrom**
*   **Visibility**: Internal.
*   **Parameters**: `asset` (Asset struct), `source` (address), `dest` (address).
*   **Description**: Safely transfers an asset from `source` to `dest`.
*   **Behavior**:
    *   If `asset.category` is ERC20:
        *   If `source` is the address of the calling contract, it calls `transfer(dest, asset.amount)` on the ERC20 contract.
        *   Otherwise, it calls `transferFrom(source, dest, asset.amount)` on the ERC20 contract.
        *   Reverts with "MultiToken: ERC20 transferFrom failed" if the external call returns false.
    *   If `asset.category` is ERC721:
        *   Calls `safeTransferFrom(source, dest, asset.id, "")` on the ERC721 contract.
    *   If `asset.category` is ERC1155:
        *   Calls `safeTransferFrom(source, dest, asset.id, amount, "")` on the ERC1155 contract. The amount used is `asset.amount` if it is non-zero, otherwise 1.
    *   If `asset.category` is CryptoKitties:
        *   Calls `transferFrom(source, dest, asset.id)` on the CryptoKitties contract.
    *   Otherwise: Reverts with "MultiToken: Unsupported category".
*   **State Changes**: Modifies the token balances/ownership on the external token contracts.
*   **Events**: None emitted by this library.
*   **Return Values**: None.

**Function: _transferAssetFrom**
*   **Visibility**: Private.
*   **Parameters**: `asset` (Asset struct), `source` (address), `dest` (address), `isSafe` (bool).
*   **Description**: Internal helper for `transferAssetFrom` and `safeTransferAssetFrom`.
*   **Behavior**: Identical to the logic described in `transferAssetFrom` and `safeTransferAssetFrom` above, branching on `isSafe` for ERC721 (using `transferFrom` vs `safeTransferFrom`).

**Function: transferAssetFromCalldata**
*   **Visibility**: Internal, Pure.
*   **Parameters**: `asset` (Asset struct), `source` (address), `dest` (address), `fromSender` (bool).
*   **Description**: Returns the ABI-encoded calldata for transferring an asset.
*   **Behavior**:
    *   If `asset.category` is ERC20:
        *   If `fromSender` is true, returns calldata for `transfer(dest, asset.amount)`.
        *   Otherwise, returns calldata for `transferFrom(source, dest, asset.amount)`.
    *   If `asset.category` is ERC721:
        *   Returns calldata for `transferFrom(source, dest, asset.id)`.
    *   If `asset.category` is ERC1155:
        *   Returns calldata for `safeTransferFrom(source, dest, asset.id, amount, "")`. The amount used is `asset.amount` if it is non-zero, otherwise 1.
    *   If `asset.category` is CryptoKitties:
        *   Returns calldata for `transferFrom(source, dest, asset.id)`.
    *   Otherwise: Reverts with "MultiToken: Unsupported category".
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**: `bytes memory` containing the encoded function call.

**Function: safeTransferAssetFromCalldata**
*   **Visibility**: Internal, Pure.
*   **Parameters**: `asset` (Asset struct), `source` (address), `dest` (address), `fromSender` (bool).
*   **Description**: Returns the ABI-encoded calldata for safely transferring an asset.
*   **Behavior**:
    *   If `asset.category` is ERC20:
        *   If `fromSender` is true, returns calldata for `transfer(dest, asset.amount)`.
        *   Otherwise, returns calldata for `transferFrom(source, dest, asset.amount)`.
    *   If `asset.category` is ERC721:
        *   Returns calldata for `safeTransferFrom(source, dest, asset.id, "")`.
    *   If `asset.category` is ERC1155:
        *   Returns calldata for `safeTransferFrom(source, dest, asset.id, amount, "")`. The amount used is `asset.amount` if it is non-zero, otherwise 1.
    *   If `asset.category` is CryptoKitties:
        *   Returns calldata for `transferFrom(source, dest, asset.id)`.
    *   Otherwise: Reverts with "MultiToken: Unsupported category".
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**: `bytes memory` containing the encoded function call.

**Function: _transferAssetFromCalldata**
*   **Visibility**: Private, Pure.
*   **Parameters**: `asset` (Asset struct), `source` (address), `dest` (address), `fromSender` (bool), `isSafe` (bool).
*   **Description**: Internal helper for calldata generation.
*   **Behavior**: Identical to the logic described in `transferAssetFromCalldata` and `safeTransferAssetFromCalldata` above, branching on `isSafe` for ERC721.

**Function: permit**
*   **Visibility**: Internal.
*   **Parameters**: `asset` (Asset struct), `owner` (address), `spender` (address), `permitData` (bytes memory).
*   **Description**: Executes an ERC2612 permit signature to approve `spender` to spend `asset.amount` of the ERC20 token on behalf of `owner`.
*   **Behavior**:
    *   Only supports `asset.category` == ERC20. Reverts with "MultiToken::Permit: Unsupported category" for other categories.
    *   Parses `permitData` which must be either 97 bytes (standard signature) or 96 bytes (compact signature).
        *   If length is 97: Extracts `deadline` (first 32 bytes), `r` (next 32), `s` (next 32), and `v` (last byte).
        *   If length is 96: Extracts `deadline` (first 32 bytes), `r` (next 32), and a combined `vs` (next 32). `s` is the lower 255 bits of `vs`. `v` is the highest bit of `vs` plus 27.
        *   If length is neither 96 nor 97: Reverts with "MultiToken::Permit: Invalid permit length".
    *   Calls `permit(owner, spender, asset.amount, deadline, v, r, s)` on the ERC20 contract.
*   **State Changes**: Modifies the allowance on the external ERC20 contract.
*   **Events**: None emitted by this library.
*   **Return Values**: None.

**Function: balanceOf**
*   **Visibility**: Internal, View.
*   **Parameters**: `asset` (Asset struct), `target` (address).
*   **Description**: Returns the balance of `target` for the specified asset.
*   **Behavior**:
    *   If `asset.category` is ERC20: Returns `balanceOf(target)` from the ERC20 contract.
    *   If `asset.category` is ERC721: Returns 1 if `ownerOf(asset.id)` is `target`, otherwise 0.
    *   If `asset.category` is ERC1155: Returns `balanceOf(target, asset.id)` from the ERC1155 contract.
    *   If `asset.category` is CryptoKitties: Returns 1 if `ownerOf(asset.id)` is `target`, otherwise 0.
    *   Otherwise: Reverts with "MultiToken: Unsupported category".
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**: `uint256` representing the balance.

**Function: approveAsset**
*   **Visibility**: Internal.
*   **Parameters**: `asset` (Asset struct), `target` (address).
*   **Description**: Approves `target` to manage the specified asset.
*   **Behavior**:
    *   If `asset.category` is ERC20: Calls `approve(target, asset.amount)` on the ERC20 contract.
    *   If `asset.category` is ERC721: Calls `approve(target, asset.id)` on the ERC721 contract.
    *   If `asset.category` is ERC1155: Calls `setApprovalForAll(target, true)` on the ERC1155 contract.
    *   If `asset.category` is CryptoKitties: Calls `approve(target, asset.id)` on the CryptoKitties contract.
    *   Otherwise: Reverts with "MultiToken: Unsupported category".
*   **State Changes**: Modifies the approval/allowance on the external token contracts.
*   **Events**: None emitted by this library.
*   **Return Values**: None.

**Function: isValid**
*   **Visibility**: Internal, Pure.
*   **Parameters**: `asset` (Asset struct).
*   **Description**: Validates the internal consistency of the Asset struct fields based on the category.
*   **Behavior**:
    *   Returns false if `asset.category` is ERC20 and `asset.id` is not 0.
    *   Returns false if `asset.category` is ERC721 or CryptoKitties and `asset.amount` is not 1.
    *   Returns false if `asset.amount` is 0 for any category.
    *   Returns true otherwise.
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**: `bool`.

**Function: isSameAs**
*   **Visibility**: Internal, Pure.
*   **Parameters**: `asset` (Asset struct), `otherAsset` (Asset struct).
*   **Description**: Compares two Asset structs to see if they refer to the same token type and ID, ignoring amounts.
*   **Behavior**:
    *   Returns true if `category`, `assetAddress`, and `id` are identical for both structs.
    *   Returns false otherwise.
*   **State Changes**: None.
*   **Events**: None.
*   **Return Values**: `bool`.

4. Math Details
*   **Rounding**: No rounding is performed. All amounts are passed directly to external contracts.
*   **Overflow**: The library relies on Solidity 0.8.0+ built-in overflow checks for any arithmetic it performs (though it performs minimal arithmetic). External token contracts are responsible for their own overflow protection.
*   **Fees**: No fees are calculated or deducted within this library.
*   **Decimals**: The library does not handle decimals. It assumes the `amount` field in the `Asset` struct is already in the correct base unit for the specific token.

5. Interactions with Other Contracts
*   **IERC20**: Used for `transfer`, `transferFrom`, `balanceOf`, `approve`.
*   **IERC20Permit**: Used for `permit` (ERC2612).
*   **IERC721**: Used for `transferFrom`, `safeTransferFrom`, `ownerOf`, `approve`.
*   **IERC1155**: Used for `safeTransferFrom`, `balanceOf`, `setApprovalForAll`.
*   **ICryptoKitties**: Used for `transferFrom`, `ownerOf`, `approve`.
*   The library does not import or call any other internal project contracts directly; it only interacts with external token contracts via their standard interfaces.