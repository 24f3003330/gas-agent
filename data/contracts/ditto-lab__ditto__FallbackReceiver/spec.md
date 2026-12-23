1. Purpose of the Contract
The `FallbackReceiver` contract acts as a temporary custodian for Non-Fungible Tokens (NFTs) and Semi-Fungible Tokens (SFTs) that are transferred from a specific "Ditto" machine contract. It allows the original owner of the token to reclaim the asset within a seven-day window. If the owner does not claim the token within this period, the contract automatically enables the sale of the token back to the Ditto machine, converting the received payment into a subsidy for the protocol.

2. State
The contract maintains the following state:
*   **Ditto Address:** An immutable reference to the address of the `IDittoMachine` contract. This is the only address permitted to send tokens to this receiver and the only address to which tokens can be sold.
*   **Claim Deadlines:** A mapping that associates a unique cryptographic key with a Unix timestamp. The key is derived from the token contract address, token ID, original owner, associated ERC20 token address, and an index. The value represents the deadline (in seconds) by which the original owner must claim the token.

3. Functions

**Constructor**
*   **Description:** Initializes the contract by setting the immutable `ditto` address.
*   **Caller:** The deployer.
*   **Reverts:** None.
*   **State Changes:** Sets the `ditto` variable to the provided address.
*   **Events:** None.
*   **Return Values:** None.

**onERC721Received**
*   **Description:** Handles the receipt of an ERC721 token. It decodes metadata from the transfer data, sets a claim deadline, and emits an event.
*   **Caller:** Any address, but effectively restricted to the `ditto` contract via internal checks.
*   **Reverts:**
    *   Reverts with no message if the `from` address (the sender of the token) is not equal to the `ditto` address.
    *   Reverts with no message if the `data` payload cannot be decoded into the expected structure: `(address, bool, uint, address, uint128, uint)`.
*   **State Changes:**
    *   Calculates a key using the Keccak-256 hash of the packed values: `msg.sender` (the NFT contract address), `id` (token ID), `owner` (decoded from data), `ERC20Contract` (decoded from data), and `index` (decoded from data).
    *   Sets `claimDeadline[key]` to the current block timestamp plus 7 days (604,800 seconds).
*   **Events:** Emits `Received721` with arguments: `nft` (msg.sender), `id`, `owner`, `token` (ERC20Contract), and `index`.
*   **Return Values:** Returns the 4-byte selector of the `onERC721Received` function to indicate successful acceptance.
*   **Edge Cases:** The `amount` parameter is ignored for ERC721. The `floor` boolean and `uint128` amount in the data payload are ignored during storage but are part of the decoding process.

**onERC1155Received**
*   **Description:** Handles the receipt of an ERC1155 token. It validates the amount, decodes metadata, sets a claim deadline, and emits an event.
*   **Caller:** Any address, but effectively restricted to the `ditto` contract via internal checks.
*   **Reverts:**
    *   Reverts with no message if the `amount` parameter is not exactly 1.
    *   Reverts with no message if the `from` address is not equal to the `ditto` address.
    *   Reverts with no message if the `data` payload cannot be decoded into the expected structure: `(address, bool, uint, address, uint128, uint)`.
*   **State Changes:**
    *   Calculates a key using the Keccak-256 hash of the packed values: `msg.sender` (the NFT contract address), `id` (token ID), `owner` (decoded from data), `ERC20Contract` (decoded from data), and `index` (decoded from data).
    *   Sets `claimDeadline[key]` to the current block timestamp plus 7 days (604,800 seconds).
*   **Events:** Emits `Received1155` with arguments: `nft` (msg.sender), `id`, `owner`, `token` (ERC20Contract), and `index`.
*   **Return Values:** Returns the 4-byte selector of the `onERC1155Received` function to indicate successful acceptance.
*   **Edge Cases:** Only single-unit transfers of ERC1155 tokens are accepted. Batch transfers are not supported by this specific function.

**claim**
*   **Description:** Allows the original owner to retrieve the NFT held by the contract before the claim deadline expires.
*   **Caller:** Any address.
*   **Reverts:**
    *   Reverts with the string `"C"` if the `claimDeadline` for the calculated key is less than or equal to the current block timestamp (i.e., the deadline has passed or is not set).
    *   Reverts if the underlying `safeTransferFrom` call fails (e.g., if the contract does not hold the token or the owner is not the correct recipient).
*   **State Changes:**
    *   Deletes the entry for the calculated key from the `claimDeadline` mapping.
*   **Events:** None.
*   **Return Values:** None.
*   **Edge Cases:** The function determines whether to use ERC721 or ERC1155 transfer logic based on the `isERC721` boolean parameter. If `isERC721` is true, it transfers a single ERC721 token. If false, it transfers one unit of an ERC1155 token. The `owner` parameter specifies the recipient of the token.

**sell**
*   **Description:** Allows the token to be sold back to the Ditto machine after the claim deadline has expired. This triggers a subsidy bump in the Ditto machine.
*   **Caller:** Any address.
*   **Reverts:**
    *   Reverts with no message if the `claimDeadline` for the calculated key is greater than or equal to the current block timestamp (i.e., the deadline has not yet passed).
    *   Reverts if the underlying `safeTransferFrom` call fails.
    *   Reverts if the `SafeCast.toUint128` conversion fails (if the balance exceeds the maximum value of uint128).
*   **State Changes:**
    *   Deletes the entry for the calculated key from the `claimDeadline` mapping.
    *   Approves the Ditto machine to spend the entire current balance of the associated ERC20 token held by this contract.
*   **Events:** None.
*   **Return Values:** None.
*   **Edge Cases:**
    *   The function constructs a data payload `abi.encode(ERC20Contract, false)` to pass to the NFT transfer. This data is likely interpreted by the Ditto machine to identify the token type and that this is a "sell" operation (as opposed to a "floor" operation, which might use `true`).
    *   The function transfers the NFT to the `ditto` address.
    *   It then reads the balance of the `ERC20Contract` token held by this contract. This implies that the Ditto machine sends the ERC20 payment to this contract during the `safeTransferFrom` call.
    *   It resets the allowance for the Ditto machine to zero and then sets it to the full balance, ensuring the Ditto machine can sweep the funds.
    *   It calls `ditto.bumpSubsidy` with the NFT address, ID, ERC20 address, `false` (indicating not a floor subsidy), and the balance amount cast to uint128.

4. Math Details
*   **Time Calculation:** The claim deadline is calculated as `block.timestamp + 7 days`. One day is defined as 86,400 seconds, so 7 days is 604,800 seconds.
*   **Key Generation:** The key for the `claimDeadline` mapping is generated using `keccak256(abi.encodePacked(...))`. The packed values are:
    1.  `msg.sender` (address of the NFT contract)
    2.  `id` (uint256 token ID)
    3.  `owner` (address of the original owner)
    4.  `ERC20Contract` (address of the associated ERC20 token)
    5.  `index` (uint256 index)
    Note: `abi.encodePacked` does not include length prefixes for dynamic types, but all types here are fixed-size (address, uint256, address, address, uint256).
*   **Overflow:** The contract uses Solidity 0.8.x, which includes built-in overflow checks. The addition of 7 days to `block.timestamp` will revert if it overflows uint256 (unlikely in practice). The `SafeCast.toUint128` in the `sell` function will revert if the ERC20 balance exceeds the maximum value of uint128.
*   **Fees/Decimals:** The contract does not apply any fees or perform decimal adjustments. It passes the raw balance of the ERC20 token to the `bumpSubsidy` function. The interpretation of decimals is handled by the Ditto machine.

5. Interactions with Other Contracts
*   **IDittoMachine:**
    *   The contract only accepts tokens from the `ditto` address.
    *   In the `sell` function, it transfers the NFT to the `ditto` address.
    *   It approves the `ditto` address to spend the ERC20 tokens it receives.
    *   It calls `ditto.bumpSubsidy` to notify the Ditto machine of the subsidy amount.
*   **ERC721:**
    *   The contract calls `safeTransferFrom` on the ERC721 contract to transfer tokens to the owner (in `claim`) or to the Ditto machine (in `sell`).
*   **ERC1155:**
    *   The contract calls `safeTransferFrom` on the ERC1155 contract to transfer one unit of the token to the owner (in `claim`) or to the Ditto machine (in `sell`).
*   **ERC20:**
    *   The contract calls `balanceOf` to determine the amount of ERC20 tokens it holds.
    *   The contract calls `approve` to grant the Ditto machine permission to spend these tokens.