1. Purpose of the Contract
The LendWrapper contract acts as a wrapper for an existing ERC721 token, enabling the original owner to lend the underlying NFT to a borrower for a specified duration without transferring permanent ownership. It issues a temporary ERC721 token to the borrower representing the right to use the underlying asset during the lending period. Upon expiration or early termination, the original owner can reclaim the underlying NFT, and the wrapper token is burned.

2. State Storage
The contract maintains the following state:
- **wrappedToken**: The address of the underlying ERC721 token contract being wrapped.
- **originalOwner**: A mapping from token ID to address, storing the address of the original depositor who initiated the lending. This is only set for tokens currently managed by this contract.
- **lendingDurations**: A mapping from token ID to a struct containing `startTime` and `endTime` (both uint256), defining the active lending window for each managed token.
- **ERC721 State**: Standard ERC721 state including token ownership (`ownerOf`), token approval, and token metadata (name, symbol), inherited from the solmate ERC721 implementation.

3. Functions and Constructor

**Constructor**
- **Parameters**: `_wrappedTokenAddress` (address), `_name` (string), `_symbol` (string).
- **Action**: Initializes the ERC721 base contract with the provided name and symbol. Sets the internal `wrappedToken` variable to `_wrappedTokenAddress`.
- **Access**: Only callable during deployment.
- **Reverts**: None specific to this contract logic, aside from standard ERC721 initialization checks.
- **State Changes**: Sets `wrappedToken`.
- **Events**: None.

**underlyingToken()**
- **Type**: Public View.
- **Action**: Returns the address of the underlying wrapped ERC721 token.
- **Access**: Public.
- **Reverts**: None.
- **Returns**: The address of `wrappedToken`.

**tokenURI(uint256 id)**
- **Type**: Public View.
- **Action**: Returns the token URI for the given ID by querying the underlying wrapped token contract.
- **Access**: Public.
- **Reverts**: None (may revert if the underlying contract reverts).
- **Returns**: The string URI from the underlying token.

**canBeCollected(uint256 _tokenId)**
- **Type**: Public View.
- **Action**: Determines if the original owner can currently collect the underlying token.
- **Access**: Public.
- **Reverts**: Reverts with the string "Unmanaged Token Id" if `originalOwner[_tokenId]` is the zero address.
- **Logic**: Returns true if the current virtual owner (at the current block timestamp) is equal to the `originalOwner[_tokenId]`.
- **Returns**: Boolean.

**virtualOwnerOf(uint256 _tokenId)**
- **Type**: Public View.
- **Action**: Returns the address of the virtual owner of the token at the current block timestamp.
- **Access**: Public.
- **Reverts**: None.
- **Returns**: Address.

**virtualOwnerAtTime(uint256 _tokenId, uint256 _timeToCheck)**
- **Type**: Public View.
- **Action**: Returns the address of the virtual owner of the token at a specific timestamp.
- **Access**: Public.
- **Reverts**: None.
- **Logic**:
    1. If `originalOwner[_tokenId]` is not the zero address (token is managed by this contract):
        - Retrieve the `lendingDurations` struct for the token.
        - If `endTime` is not zero AND `startTime` is less than or equal to `_timeToCheck` AND `_timeToCheck` is strictly less than `endTime`, return the current ERC721 owner of the wrapper token (`ownerOf[_tokenId]`).
        - Otherwise, return `originalOwner[_tokenId]`.
    2. If `originalOwner[_tokenId]` is the zero address (token is not managed by this contract):
        - Determine the direct owner of the underlying token via `wrappedToken.ownerOf(_tokenId)`.
        - If the direct owner is a contract, check if it supports the ILendWrapper interface (ID `0x48bbd5ac`).
        - If it supports the interface, return the result of calling `virtualOwnerOf(_tokenId)` on that contract.
        - Otherwise, return the direct owner address.
- **Returns**: Address.

**lendOut(uint256 _tokenId, address _borrower, uint256 _startTime, uint256 _durationInSeconds)**
- **Type**: External.
- **Action**: Initiates a lending period for an underlying NFT.
- **Access**: Any address (intended for the original owner).
- **Reverts**:
    - "Duration must > 0" if `_durationInSeconds` is zero.
    - "Lending period expired" if `_startTime + _durationInSeconds` is less than or equal to `block.timestamp`.
    - Standard ERC721/ERC721Receiver reverts if the underlying token transfer fails (e.g., caller does not own the token or is not approved).
- **State Changes**:
    - Sets `originalOwner[_tokenId]` to `msg.sender`.
    - Sets `lendingDurations[_tokenId]` to a struct with `startTime` = `_startTime` and `endTime` = `_startTime + _durationInSeconds`.
    - Mints a new wrapper ERC721 token with ID `_tokenId` to `_borrower`.
    - Transfers the underlying ERC721 token with ID `_tokenId` from `msg.sender` to this contract.
- **Events**: Emits `Lent(msg.sender, _borrower, _tokenId, _startTime, endTime)`.
- **Returns**: None.

**terminateLending(uint256 _tokenId)**
- **Type**: External.
- **Action**: Allows the borrower to end the lending period early.
- **Access**: Only the current owner of the wrapper token (the borrower).
- **Reverts**:
    - "Only borrower can terminate" if `msg.sender` is not the current owner of the wrapper token (`ownerOf[_tokenId]`).
    - "Lending already expired" if `block.timestamp` is greater than or equal to `lendingDurations[_tokenId].endTime`.
- **State Changes**:
    - Deletes the entry in `lendingDurations[_tokenId]`.
- **Events**: Emits `LendingTerminated(msg.sender, _tokenId)`.
- **Returns**: None.

**collect(uint256 _tokenId)**
- **Type**: External.
- **Action**: Allows the original owner to reclaim the underlying NFT.
- **Access**: Any address, but restricted by logic to the original owner.
- **Reverts**:
    - "Token can't be collected" if `canBeCollected(_tokenId)` returns false. This occurs if the token is not managed by this contract, or if the current virtual owner is not the original owner (i.e., the lending period is still active and the borrower holds the wrapper).
    - Standard ERC721 reverts if the underlying token transfer fails.
- **State Changes**:
    - Sets `originalOwner[_tokenId]` to the zero address.
    - Deletes the entry in `lendingDurations[_tokenId]`.
    - Burns the wrapper ERC721 token with ID `_tokenId`.
    - Transfers the underlying ERC721 token with ID `_tokenId` from this contract to the original owner.
- **Events**: Emits `Collected(owner, _tokenId)`, where `owner` is the address stored in `originalOwner[_tokenId]` before it was cleared.
- **Returns**: None.

**onERC721Received(address operator, address from, uint256 tokenId, bytes calldata data)**
- **Type**: External.
- **Action**: Handles incoming ERC721 transfers to this contract.
- **Access**: Only callable by the underlying wrapped token contract.
- **Reverts**:
    - "Only supports wrapped" if `msg.sender` is not the address of `wrappedToken`.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The selector of the `onERC721Received` function.

**supportsInterface(bytes4 interfaceID)**
- **Type**: Public Pure.
- **Action**: Checks if the contract supports a specific interface.
- **Access**: Public.
- **Reverts**: None.
- **Returns**: True if the interface ID is `0x01ffc9a7` (ERC165), `0x80ac58cd` (ERC721), `0x5b5e139f` (ERC721Metadata), or `0x48bbd5ac` (ILendWrapper). False otherwise.

4. Math Details
- **Time Calculation**: The `endTime` is calculated as `_startTime + _durationInSeconds`. Solidity 0.8.11 includes built-in overflow checks, so if this sum exceeds the maximum uint256 value, the transaction will revert.
- **Rounding**: No rounding is involved; all time values are in seconds.
- **Fees**: No fees are charged by this contract.
- **Decimals**: Not applicable as this is an NFT wrapper, not a fungible token.

5. Interactions with Other Contracts
- **Underlying ERC721 Token**: The contract interacts with the `wrappedToken` address provided in the constructor. It calls `transferFrom` to move the underlying NFT into the wrapper during `lendOut` and out of the wrapper during `collect`. It calls `ownerOf` and `tokenURI` for view functions. It expects the underlying token to call `onERC721Received` on this contract when transferring NFTs to it.
- **Other LendWrapper Contracts**: In the `virtualOwnerAtTime` function, if the direct owner of an unmanaged NFT is a contract, the contract checks if that contract supports the ILendWrapper interface (ID `0x48bbd5ac`). If so, it calls `virtualOwnerOf` on that contract to determine the true owner. This allows for nested wrapping scenarios.
- **ERC721 Receiver**: The contract implements the `IERC721Receiver` interface to safely receive ERC721 tokens.