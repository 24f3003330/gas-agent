1. Purpose of the Contract

The RageRouter is a smart contract that facilitates "ragequit" redemptions, allowing users to exit a treasury (vault) by burning a specific redemption token. It calculates a fair share of the treasury's assets based on the proportion of the redemption token being burned relative to the total supply (or supply excluding a specific burner's balance). The contract supports ERC20, ERC721, and ERC1155 tokens for both the redemption asset and the assets being withdrawn, and it supports both direct calls and EIP-712 signed messages for configuration and redemption.

2. State

The contract maintains the following state:
*   **Redemptions**: A nested mapping that stores redemption configurations. The structure is `mapping(address treasury => mapping(address token => mapping(uint256 id => Redemption)))`. Each `Redemption` struct contains:
    *   `burner`: The address that receives the redemption token if it is not burned (zero address means burn).
    *   `trigger`: An `int88` value representing a Unix timestamp. If positive, it is the start time for redemption. If negative, it is the deadline (end time) for redemption.
    *   `std`: An enum indicating the standard of the redemption token (ERC20, ERC721, or ERC1155).
*   **Nonces**: A mapping `mapping(address => uint256)` that tracks the EIP-712 nonce for each address to prevent signature replay attacks.
*   **Immutable Domain Separator Data**:
    *   `INITIAL_CHAIN_ID`: The chain ID at the time of deployment.
    *   `INITIAL_DOMAIN_SEPARATOR`: The pre-computed EIP-712 domain separator for the initial chain ID.

3. Functions

**Constructor**
*   **Action**: Initializes the contract by storing the current chain ID and computing the initial EIP-712 domain separator.
*   **Caller**: Only the deployer.
*   **Reverts**: None.
*   **State Changes**: Sets `INITIAL_CHAIN_ID` and `INITIAL_DOMAIN_SEPARATOR`.
*   **Events**: None.
*   **Returns**: None.

**setRagequit (Direct Call)**
*   **Signature**: `setRagequit(address burner, address token, Standard std, uint256 id, int88 trigger)`
*   **Action**: Configures a redemption for the caller's treasury. The caller (`msg.sender`) is treated as the `treasury`.
*   **Caller**: Any address.
*   **Reverts**: None.
*   **State Changes**:
    *   Updates `redemptions[msg.sender][token][id]` with the provided `burner`, `trigger`, and `std`.
*   **Events**: Emits `RagequitSet(treasury=msg.sender, burner, token, std, id, trigger)`.
*   **Returns**: None.
*   **Edge Cases**: If `burner` is the zero address, the redemption token will be burned. Otherwise, it will be transferred to `burner`.

**setRagequit (Signed Message)**
*   **Signature**: `setRagequit(address treasury, address burner, address token, Standard std, uint256 id, int88 trigger, uint8 v, bytes32 r, bytes32 s)`
*   **Action**: Configures a redemption for a specified `treasury` using an EIP-712 signature.
*   **Caller**: Any address (relayer).
*   **Reverts**:
    *   `InvalidSig()`: If the signature is invalid, the signer does not match `treasury`, or `treasury` is the zero address.
*   **State Changes**:
    *   Increments `nonces[treasury]`.
    *   Updates `redemptions[treasury][token][id]` with the provided `burner`, `trigger`, and `std`.
*   **Events**: Emits `RagequitSet(treasury, burner, token, std, id, trigger)`.
*   **Returns**: None.
*   **Edge Cases**: The signature must be valid for the `treasury` address. The nonce is incremented before verification to prevent replay.

**ragequit (Direct Call)**
*   **Signature**: `ragequit(address treasury, address token, uint256 id, Withdrawal[] calldata withdrawals, uint256 quitAmount)`
*   **Action**: Executes a redemption for the caller (`msg.sender`) against a specified `treasury`.
*   **Caller**: Any address.
*   **Reverts**:
    *   `Triggered()`: If the current block timestamp is outside the valid redemption window defined by `trigger`.
        *   If `trigger >= 0`: Reverts if `block.timestamp < trigger`.
        *   If `trigger < 0`: Reverts if `block.timestamp > -trigger`.
    *   `NotOwner()`: If the redemption token is ERC721 and `msg.sender` does not own the NFT with ID `quitAmount`.
    *   `InvalidAssetOrder()`: If the `withdrawals` array contains duplicate asset addresses or is not sorted in strictly ascending order by asset address.
*   **State Changes**:
    *   Transfers or burns the redemption token from `msg.sender`.
    *   Transfers assets from `treasury` to `msg.sender` based on the calculated fair share.
*   **Events**: Emits `Ragequit(redeemer=msg.sender, treasury, token, id, withdrawals, quitAmount)`.
*   **Returns**: None.
*   **Edge Cases**:
    *   **ERC20 Redemption**:
        *   If `burner` is zero: Burns `quitAmount` from `msg.sender` using `burnFrom`. Supply is total supply.
        *   If `burner` is not zero: Transfers `quitAmount` from `msg.sender` to `burner`. Supply is total supply minus `burner`'s balance.
    *   **ERC721 Redemption**:
        *   `quitAmount` is treated as the NFT ID.
        *   If `burner` is zero: Burns the NFT. Supply is total supply.
        *   If `burner` is not zero: Transfers the NFT to `burner`. Supply is total supply minus `burner`'s balance.
        *   After processing, `quitAmount` is set to 1 for the fair share calculation (since one NFT is burned/transferred).
    *   **ERC1155 Redemption**:
        *   If `burner` is zero: Burns `quitAmount` of token `id` from `msg.sender`. Supply is total supply of token `id`.
        *   If `burner` is not zero: Transfers `quitAmount` of token `id` from `msg.sender` to `burner`. Supply is total supply of token `id` minus `burner`'s balance of token `id`.
    *   **Withdrawals**:
        *   For each withdrawal, the amount to redeem is calculated as `(quitAmount * treasury_balance) / supply`.
        *   If the calculated amount is non-zero, it is transferred from `treasury` to `msg.sender`.
        *   Withdrawals can be for ERC20 (using `balanceOf`) or ERC1155 (using `balanceOf` with ID).

**ragequit (Signed Message)**
*   **Signature**: `ragequit(address redeemer, address treasury, address token, uint256 id, Withdrawal[] calldata withdrawals, uint256 quitAmount, uint8 v, bytes32 r, bytes32 s)`
*   **Action**: Executes a redemption for a specified `redeemer` against a specified `treasury` using an EIP-712 signature.
*   **Caller**: Any address (relayer).
*   **Reverts**:
    *   `Triggered()`: Same conditions as the direct call version.
    *   `InvalidSig()`: If the signature is invalid, the signer does not match `redeemer`, or `redeemer` is the zero address.
    *   `NotOwner()`: If the redemption token is ERC721 and `redeemer` does not own the NFT with ID `quitAmount`.
    *   `InvalidAssetOrder()`: Same conditions as the direct call version.
*   **State Changes**:
    *   Increments `nonces[redeemer]`.
    *   Transfers or burns the redemption token from `redeemer`.
    *   Transfers assets from `treasury` to `redeemer` based on the calculated fair share.
*   **Events**: Emits `Ragequit(redeemer, treasury, token, id, withdrawals, quitAmount)`.
*   **Returns**: None.
*   **Edge Cases**: Same as the direct call version, but the token is transferred/burned from `redeemer` and assets are sent to `redeemer`.

4. Math Details

*   **Fair Share Calculation**: The amount of each asset to redeem is calculated using `mulDivDown(quitAmount, treasury_balance, supply)`. This function performs integer division with rounding down (truncation).
    *   `quitAmount`: The amount of redemption token burned/transferred.
    *   `treasury_balance`: The balance of the asset in the treasury (for ERC20) or the balance of the specific token ID in the treasury (for ERC1155).
    *   `supply`: The total supply of the redemption token (or supply excluding the burner's balance).
*   **Rounding**: All division operations round down. This means the redeemer may receive slightly less than their exact proportional share due to truncation.
*   **Overflow**: The contract uses `unchecked` blocks for nonce increments and supply calculations where overflow is not expected (e.g., nonce increments, supply subtraction where burner balance is guaranteed to be less than total supply).
*   **Decimals**: The contract does not handle decimals explicitly. It assumes that the `quitAmount` and `treasury_balance` are in the same units (e.g., both in wei for ERC20). The caller is responsible for ensuring that the amounts are correctly scaled.

5. Interactions with Other Contracts

*   **TokenBurn**: Used to burn ERC20 and ERC1155 tokens. The contract calls `burnFrom` for ERC20 and `burn` for ERC1155.
*   **TokenSupply**: Used to query total supply and balances of ERC20, ERC721, and ERC1155 tokens.
*   **ERC1155STF**: Used to safely transfer ERC1155 tokens.
*   **SafeTransfer**: Used to safely transfer ERC20 and ERC721 tokens.
*   **SelfPermit**: Inherited to allow self-permitting of ERC20 tokens (though not explicitly used in the provided code, it is part of the contract's interface).
*   **Multicallable**: Inherited to allow multiple calls to be bundled into a single transaction.
*   **ReentrancyGuard**: Inherited to prevent reentrancy attacks in the `setRagequit` and `ragequit` functions.