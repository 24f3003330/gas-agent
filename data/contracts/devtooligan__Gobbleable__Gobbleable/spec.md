1. Purpose of the Contract
The Gobbleable contract acts as a wrapper or proxy for a specific ArtGobblers NFT, allowing it to be "gobbled" by another Gobbler while retaining the original owner's ability to manage the NFT's associated virtual goo balance and staking positions. It implements a "Goo Discharge Portal" mechanism that allows the original owner to interact with the underlying ArtGobblers and GooStew protocols even after the NFT has been transferred into the belly of another Gobbler. The contract also forwards any unrecognized calls to the ArtGobblers contract to maintain full compatibility with the NFT's standard interface.

2. State Variables
The contract maintains the following state:
- `gobblers`: The immutable address of the ArtGobblers contract.
- `id`: The immutable token ID of the specific ArtGobblers NFT wrapped by this contract.
- `owner`: The address of the current owner of the wrapped Gobbler. Initially set to the zero address, it is updated to the actual owner upon wrapping and subsequently updated to the ArtGobblers contract address when the Gobbler is gobbled.
- `goo`: The immutable address of the Goo ERC20 token.
- `goostew`: The immutable address of the GooStew contract.
- `gobblerStakingId`: A mutable identifier representing the staking position of the Gobbler in the GooStew contract.
- `operator`: Inherited from the `Operated` contract, this is the immutable address authorized to perform administrative actions on behalf of the owner.

3. Functions and Constructor

**Constructor**
- **Parameters**: `goo_` (address of Goo token), `goostew_` (address of GooStew), `gobblers_` (address of ArtGobblers), `id_` (token ID of the Gobbler), `operator_` (address of the operator), `gooamount` (amount of Goo to transfer).
- **Access**: Public (called during deployment).
- **Behavior**: Initializes the immutable variables `goo`, `gobblers`, `goostew`, and `id`. Sets the `operator` via the `Operated` base contract. If `gooamount` is greater than zero, it transfers that amount of Goo tokens from the caller (`msg.sender`) to this contract.
- **Reverts**: Reverts if the Goo transfer fails (standard ERC20 revert).
- **Events**: None.
- **Returns**: None.

**wrap**
- **Parameters**: None.
- **Access**: External, callable only by the `operator` (`onlyOperator`) and only if the contract is not already wrapped (`unwrapped` modifier, which requires `owner` to be the zero address).
- **Behavior**:
  1. Retrieves the current owner of the Gobbler NFT from the ArtGobblers contract and stores it in the `owner` variable.
  2. Transfers the Gobbler NFT from the `operator` address to this contract using `safeTransferFrom`. Note: The `operator` must hold the NFT or be approved to transfer it.
  3. Approves the `owner` address to spend an unlimited amount of Goo tokens held by this contract.
  4. Approves the `goostew` contract address to spend an unlimited amount of Goo tokens held by this contract.
  5. Approves the `gobblers` contract address to spend an unlimited amount of Goo tokens held by this contract.
  6. Approves the `goostew` contract to manage the specific Gobbler NFT (`id`) held by this contract.
- **Reverts**:
  - Reverts with string "ALREADY WRAPPED" if `owner` is not the zero address.
  - Reverts if the caller is not the `operator`.
  - Reverts if the NFT transfer fails (e.g., operator does not own the NFT).
- **Events**: None.
- **Returns**: None.

**addGoo**
- **Parameters**: `gooAmount` (amount of Goo to add).
- **Access**: External, callable only by the `operator`.
- **Behavior**: Calls the `addGoo` function on the ArtGobblers contract with the specified amount. This increases the virtual goo balance associated with this contract's address in the ArtGobblers system.
- **Reverts**: Reverts if the caller is not the `operator` or if the underlying ArtGobblers call reverts.
- **Events**: None.
- **Returns**: None.

**gobble**
- **Parameters**: `nft` (address of the NFT to gobble), `nftId` (ID of the NFT to gobble), `isERC1155` (boolean indicating if the target is an ERC1155).
- **Access**: External, callable only by the `operator`.
- **Behavior**: Calls the `gobble` function on the ArtGobblers contract, passing the wrapped Gobbler's `id`, the target NFT details, and the type flag. This allows the wrapped Gobbler to consume another NFT.
- **Reverts**: Reverts if the caller is not the `operator` or if the underlying ArtGobblers call reverts.
- **Events**: None.
- **Returns**: None.

**gooBalance**
- **Parameters**: None.
- **Access**: External, view.
- **Behavior**: Queries the ArtGobblers contract for the virtual goo balance associated with this contract's address.
- **Reverts**: None.
- **Events**: None.
- **Returns**: `uint256` representing the virtual goo balance.

**ownerOf**
- **Parameters**: `id_` (token ID to check).
- **Access**: External.
- **Behavior**: If the provided `id_` matches the wrapped Gobbler's `id`, it returns the current `owner` address stored in the contract. If the IDs do not match, the function returns nothing (implicit zero address).
- **Reverts**: None.
- **Events**: None.
- **Returns**: `address` of the owner if IDs match, otherwise zero address.

**mintFromGoo**
- **Parameters**: `maxPrice` (maximum price to pay for minting), `useVirtualBalance` (boolean indicating whether to use virtual goo balance).
- **Access**: External, callable only by the `operator`.
- **Behavior**:
  1. Calls `mintFromGoo` on the ArtGobblers contract to mint a new Gobbler NFT.
  2. Immediately transfers the newly minted Gobbler NFT from this contract to the current `owner` address.
- **Reverts**: Reverts if the caller is not the `operator`, if the mint fails, or if the transfer fails.
- **Events**: None.
- **Returns**: `uint256` representing the ID of the newly minted Gobbler.

**removeGoo**
- **Parameters**: `gooAmount` (amount of Goo to remove).
- **Access**: External, callable only by the `operator`.
- **Behavior**: Calls the `removeGoo` function on the ArtGobblers contract to decrease the virtual goo balance associated with this contract.
- **Reverts**: Reverts if the caller is not the `operator` or if the underlying ArtGobblers call reverts.
- **Events**: None.
- **Returns**: None.

**retrieveGoo**
- **Parameters**: `gooAmount` (amount of Goo to retrieve), `to` (recipient address).
- **Access**: External, callable only by the `operator`.
- **Behavior**: Transfers the specified amount of Goo tokens from this contract to the `to` address.
- **Reverts**: Reverts if the caller is not the `operator` or if the contract does not have sufficient Goo balance.
- **Events**: None.
- **Returns**: None.

**transferFrom**
- **Parameters**: `from` (sender address), `to` (recipient address), `id_` (token ID).
- **Access**: External.
- **Behavior**: This function is specifically designed to be called by the ArtGobblers contract when the wrapped Gobbler is being gobbled by another Gobbler.
  1. Verifies that the caller is the ArtGobblers contract.
  2. Verifies that the `id_` matches the wrapped Gobbler's ID, the `from` address matches the `operator`, and the `to` address matches the ArtGobblers contract address.
  3. Updates the `owner` variable to the ArtGobblers contract address.
  4. Emits the `Gobbled` event.
- **Reverts**:
  - Reverts with string "ONLY ARTGOBBLERS CAN CALL" if `msg.sender` is not the ArtGobblers contract.
  - Reverts with string "ONLY ARTGOBBLERS" if the parameters do not match the expected values (ID mismatch, `from` is not operator, or `to` is not ArtGobblers).
- **Events**: Emits `Gobbled()`.
- **Returns**: None.

**gooStewDeposit**
- **Parameters**: `amount` (amount of Goo to deposit).
- **Access**: External, callable only by the `operator`.
- **Behavior**:
  1. If `amount` is greater than zero, transfers that amount of Goo from the caller to this contract.
  2. Calls `deposit` on the GooStew contract, passing an array containing the wrapped Gobbler's `id` and the `amount` of Goo.
  3. Updates the `gobblerStakingId` state variable with the returned staking ID.
- **Reverts**: Reverts if the caller is not the `operator`, if the Goo transfer fails, or if the GooStew deposit fails.
- **Events**: None.
- **Returns**: `uint256` (staking ID), `uint32` (gobbler sum multiples), `uint256` (goo shares).

**gooStewRedeemGooShares**
- **Parameters**: `shares` (amount of shares to redeem).
- **Access**: External, callable only by the `operator`.
- **Behavior**: Calls `redeemGooShares` on the GooStew contract to convert shares back into Goo tokens.
- **Reverts**: Reverts if the caller is not the `operator` or if the GooStew redemption fails.
- **Events**: None.
- **Returns**: `uint256` representing the amount of Goo redeemed.

**gooStewRedeemGobbler**
- **Parameters**: None.
- **Access**: External, callable only by the `operator`.
- **Behavior**: Calls `redeemGobblers` on the GooStew contract, passing the stored `gobblerStakingId` and an array containing the wrapped Gobbler's `id`. This unstakes the Gobbler and returns any associated Goo.
- **Reverts**: Reverts if the caller is not the `operator` or if the GooStew redemption fails.
- **Events**: None.
- **Returns**: `uint256` representing the amount of Goo redeemed.

**approve**
- **Parameters**: `spender` (address), `id_` (token ID).
- **Access**: External.
- **Behavior**: Always reverts. This function is disabled to prevent standard ERC721 approval mechanisms from being used on the wrapped Gobbler.
- **Reverts**: Always reverts with custom error `InvalidActionForGobbleableGobbler()`.
- **Events**: None.
- **Returns**: None.

**gobble (4-arg version)**
- **Parameters**: `gobblerId` (uint256), `nft` (address), `id_` (uint256), `isERC1155` (bool).
- **Access**: External.
- **Behavior**: Always reverts. This function is disabled to prevent direct gobbling actions that bypass the operator-only `gobble` function.
- **Reverts**: Always reverts with custom error `InvalidActionForGobbleableGobbler()`.
- **Events**: None.
- **Returns**: None.

**safeTransferFrom (4-arg version)**
- **Parameters**: `from` (address), `to` (address), `id_` (uint256), `data` (bytes).
- **Access**: External.
- **Behavior**: Always reverts. This function is disabled to prevent standard ERC721 transfers.
- **Reverts**: Always reverts with custom error `InvalidActionForGobbleableGobbler()`.
- **Events**: None.
- **Returns**: None.

**setApprovalForAll**
- **Parameters**: `operator` (address), `approved` (bool).
- **Access**: External.
- **Behavior**: Always reverts. This function is disabled to prevent standard ERC721 operator approvals.
- **Reverts**: Always reverts with custom error `InvalidActionForGobbleableGobbler()`.
- **Events**: None.
- **Returns**: None.

**safeTransferFrom (3-arg version)**
- **Parameters**: `from` (address), `to` (address), `id_` (uint256).
- **Access**: External.
- **Behavior**: Always reverts. This function is disabled to prevent standard ERC721 transfers.
- **Reverts**: Always reverts with custom error `InvalidActionForGobbleableGobbler()`.
- **Events**: None.
- **Returns**: None.

**onERC721Received**
- **Parameters**: `from` (address), `to` (address), `id` (uint256), `data` (bytes).
- **Access**: External.
- **Behavior**: Returns the function selector for `onERC721Received`. This indicates that the contract accepts ERC721 tokens.
- **Reverts**: None.
- **Events**: None.
- **Returns**: `bytes4` selector.

**fallback**
- **Parameters**: None.
- **Access**: External (catches all unmatched calls).
- **Behavior**: Forwards the entire call data to the ArtGobblers contract. This allows the Gobbleable contract to act as a transparent proxy for any ArtGobblers functions not explicitly defined in the Gobbleable contract (such as `tokenURI`, `name`, `symbol`, etc.). The return data from the ArtGobblers contract is returned directly to the caller.
- **Reverts**: Reverts if the forwarded call to ArtGobblers fails.
- **Events**: None.
- **Returns**: Whatever the ArtGobblers contract returns for the given function signature.

4. Math Details
- **Rounding**: No rounding is performed within this contract. All arithmetic is delegated to the underlying ArtGobblers and GooStew contracts.
- **Overflow**: The contract relies on Solidity 0.8.x built-in overflow checks. No explicit overflow protection is implemented beyond the language default.
- **Fees**: No fees are taken by this contract. All value transfers are direct to the underlying protocols or specified recipients.
- **Decimals**: The contract does not handle decimals directly. It assumes the Goo token and underlying protocols manage their own precision.

5. Interactions with Other Contracts
- **ArtGobblers (`IArtGobblers`)**:
  - The Gobbleable contract holds the NFT and interacts with ArtGobblers for all Gobbler-specific actions (gobbling, minting, adding/removing virtual goo, checking balances).
  - It approves the GooStew contract to manage the NFT.
  - It approves the Goo token for spending by the owner, GooStew, and ArtGobblers.
  - It forwards unrecognized calls to ArtGobblers via the fallback function.
  - It updates its internal `owner` state when ArtGobblers calls `transferFrom` during a gobble event.
- **GooStew (`IGooStew`)**:
  - The Gobbleable contract deposits the NFT and Goo into GooStew for staking.
  - It redeems Goo shares and unstakes the Gobbler from GooStew.
  - It approves GooStew to spend Goo tokens and manage the NFT.
- **Goo Token (`IERC20`)**:
  - The Gobbleable contract holds Goo tokens and transfers them to the owner, GooStew, or other recipients as directed by the operator.
  - It approves various addresses to spend Goo tokens on its behalf.