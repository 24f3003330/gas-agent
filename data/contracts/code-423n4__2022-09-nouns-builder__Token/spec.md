1. Purpose of the Contract
This contract serves as the ERC-721 governance token for a DAO, managing the issuance, vesting, and metadata of unique digital assets. It integrates with an external auction house to handle public bidding and minting, while simultaneously executing a pre-defined vesting schedule for DAO founders. The contract supports proxy upgrades to allow for future functionality changes while maintaining state continuity.

2. State Storage
The contract maintains the following state:
- **Manager Address**: An immutable reference to the contract upgrade manager.
- **Settings**: A struct containing:
    - `totalSupply`: The cumulative count of all tokens ever minted (including those burned or vested).
    - `numFounders`: The total number of founders registered.
    - `totalOwnership`: The sum of ownership percentages allocated to all founders.
    - `metadataRenderer`: The address of the contract responsible for generating token metadata.
    - `auction`: The address of the authorized auction house.
- **Founders**: An array of Founder structs, where each struct contains:
    - `wallet`: The address of the founder.
    - `vestExpiry`: The timestamp after which the founder stops receiving vested tokens.
    - `ownershipPct`: The percentage of the total token supply allocated to this founder.
- **Token Recipients**: A mapping from a "base token ID" (0-99) to a Founder struct. This mapping indicates which founder is scheduled to receive tokens with specific IDs modulo 100.
- **ERC721 State**: Standard ERC721 ownership, approval, and balance data, as well as voting power data from the ERC721Votes extension.
- **Reentrancy Guard**: A flag to prevent reentrant calls.

3. Functions and Constructor

**Constructor**
- **Action**: Sets the immutable `manager` variable to the provided address.
- **Caller**: The deployer.
- **Reverts**: None.
- **State Changes**: Sets `manager`.
- **Events**: None.
- **Returns**: None.

**initialize**
- **Action**: Initializes the contract state, including founders, token metadata, and external integrations.
- **Caller**: Must be the `manager` address.
- **Reverts**:
    - `ONLY_MANAGER()`: If `msg.sender` is not the `manager`.
    - `INVALID_FOUNDER_OWNERSHIP()`: If the sum of `ownershipPct` for all founders exceeds 100.
- **State Changes**:
    - Initializes the reentrancy guard.
    - Adds founders to the `founders` array and calculates their vesting schedules in the `tokenRecipient` mapping.
    - Decodes `_initStrings` to extract the token name and symbol, then initializes the ERC721 token with these values.
    - Sets `settings.metadataRenderer` and `settings.auction`.
- **Events**:
    - `MintScheduled(tokenId, founderId, founder)`: Emitted for each token ID allocated to a founder during the vesting calculation.
- **Returns**: None.
- **Edge Cases**: Founders with `ownershipPct` of 0 are skipped in the vesting calculation but are still counted in `numFounders` if they are part of the input array (note: the code increments `settings.numFounders` inside the loop only if `founderPct != 0`, but `settings.numFounders` is overwritten at the end with `uint8(numFounders)` where `numFounders` is the length of the input array. This implies `numFounders` reflects the total input length, while the `founder` array indices correspond to the order of non-zero founders? *Correction based on code*: `settings.numFounders` is incremented inside the loop for each valid founder. Then at the end, `settings.numFounders = uint8(numFounders)` overwrites it with the total length of the input array. This creates a discrepancy if some founders have 0 ownership. However, `getFounders` uses `settings.numFounders` to iterate. If `numFounders` is the total input length, but only some were added to the `founder` array, `getFounders` might return empty structs for skipped indices. The spec should note that `numFounders` is set to the length of the input array, while the `founder` array is populated sequentially for non-zero founders. This is a potential logic quirk in the original code, but the spec must describe the code's behavior: `settings.numFounders` is set to the length of the `_founders` array. The `founder` array is populated with indices 0 to N-1 for each founder with non-zero ownership.

**mint**
- **Action**: Mints a new token to the auction house, skipping any token IDs reserved for founders who are still within their vesting period.
- **Caller**: Must be the `auction` address.
- **Reverts**:
    - `ONLY_AUCTION()`: If `msg.sender` is not the `auction` address.
    - `NO_METADATA_GENERATED()`: If the metadata renderer fails to generate metadata for the minted token.
- **State Changes**:
    - Increments `settings.totalSupply`.
    - If the token ID corresponds to a founder's vesting slot (via `tokenRecipient` mapping) and the founder is still vesting, the token is minted to the founder instead of the auction.
    - If the founder has finished vesting, the entry in `tokenRecipient` is deleted.
    - Mints the token to either the auction or the founder.
- **Events**:
    - `Transfer`: Standard ERC721 transfer event.
    - `MintScheduled`: Not emitted here, only during initialization.
- **Returns**: The `tokenId` of the token minted to the auction.
- **Edge Cases**: The function loops until it finds a token ID that is not reserved for a currently vesting founder. If a founder's vesting expires, the next mint for that base ID will go to the auction, and the reservation is cleared.

**burn**
- **Action**: Burns a specific token.
- **Caller**: Must be the `auction` address.
- **Reverts**:
    - `ONLY_AUCTION()`: If `msg.sender` is not the `auction` address.
    - Standard ERC721 reverts if the token does not exist or the caller is not the owner/approved (though the auction is the owner, so this is unlikely to fail unless the token was transferred).
- **State Changes**:
    - Removes the token from the ERC721 state.
- **Events**:
    - `Transfer`: Standard ERC721 transfer event to the zero address.
- **Returns**: None.

**tokenURI**
- **Action**: Returns the URI for a specific token.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The string URI from the `metadataRenderer`.

**contractURI**
- **Action**: Returns the URI for the contract.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The string URI from the `metadataRenderer`.

**totalFounders**
- **Action**: Returns the number of founders.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `settings.numFounders`.

**totalFounderOwnership**
- **Action**: Returns the total percentage ownership allocated to founders.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `settings.totalOwnership`.

**getFounder**
- **Action**: Returns the details of a specific founder.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The `Founder` struct for the given ID.

**getFounders**
- **Action**: Returns an array of all founder details.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: An array of `Founder` structs of length `settings.numFounders`.

**getScheduledRecipient**
- **Action**: Returns the founder scheduled to receive a token with the given ID.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The `Founder` struct associated with `tokenId % 100` in the `tokenRecipient` mapping. Note: This does not check vesting expiry.

**totalSupply**
- **Action**: Returns the total supply of tokens.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `settings.totalSupply`.

**auction**
- **Action**: Returns the address of the auction house.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `settings.auction`.

**metadataRenderer**
- **Action**: Returns the address of the metadata renderer.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `settings.metadataRenderer`.

**owner**
- **Action**: Returns the address of the owner.
- **Caller**: Anyone.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: The owner address from the `metadataRenderer`.

**_authorizeUpgrade**
- **Action**: Authorizes a contract upgrade.
- **Caller**: Must be the `owner` (from metadata renderer).
- **Reverts**:
    - `ONLY_OWNER()`: If `msg.sender` is not the owner.
    - `INVALID_UPGRADE(newImpl)`: If the manager does not recognize the new implementation as a valid upgrade.
- **State Changes**: None (this is a view function called by the proxy logic).
- **Events**: None.
- **Returns**: None.

4. Math Details
- **Ownership Percentages**: Ownership is stored as an integer percentage (0-100). The sum of all founder ownership percentages must not exceed 100.
- **Vesting Schedule Calculation**:
    - For a founder with `ownershipPct` P, the schedule step is `100 / P`.
    - Tokens are assigned to the founder at base IDs: `0`, `100/P`, `200/P`, ..., up to P tokens.
    - The base ID is calculated as `tokenId % 100`.
    - Example: If P=10, step=10. Base IDs: 0, 10, 20, ..., 90.
    - If P=3, step=33. Base IDs: 0, 33, 66. (Note: 33*3=99, so the last token is at 66. The next would be 99, but the loop runs `j < P`, so only 3 tokens are assigned).
- **Rounding**: Integer division is used for the schedule step, which truncates. This means the distribution may not be perfectly uniform if 100 is not divisible by P, but the total number of tokens assigned is exactly P.
- **Overflow**: The code uses `unchecked` blocks for loops and increments, assuming that the total supply and founder counts will not exceed the maximum uint256 or uint8 limits in practice.

5. Interactions with Other Contracts
- **IManager**: Used to verify the caller in `initialize` and to validate upgrades in `_authorizeUpgrade`.
- **IBaseMetadata (metadataRenderer)**: Called in `_mint` to generate metadata (`onMinted`) and in `tokenURI`/`contractURI`/`owner` to fetch metadata and ownership info.
- **Auction House**: The only entity allowed to call `mint` and `burn`. The auction house is the initial recipient of all non-vested tokens.
- **ERC721Votes**: Provides voting functionality based on token ownership.
- **UUPS**: Provides the upgradeable proxy pattern.