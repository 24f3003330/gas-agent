1. Purpose of the Contract
The BvbProtocol contract facilitates the creation, matching, settlement, and secondary trading of binary option contracts between two parties, referred to as the Bull and the Bear. It acts as a non-custodial escrow for the underlying assets (ERC20 tokens or WETH) and manages the lifecycle of these contracts from order creation through expiration or settlement. Additionally, it allows position holders to sell their open positions to other users via signed sell orders, providing liquidity to the market.

2. State Variables
The contract maintains the following state:
- **Protocol Configuration**:
  - `weth`: The immutable address of the Wrapped Ether (WETH) contract.
  - `fee`: The current protocol fee rate, expressed in basis points (where 1000 represents 100%).
  - `allowedAsset`: A mapping from ERC20 token addresses to a boolean indicating if the asset is permitted for trading.
  - `allowedCollection`: A mapping from ERC721 collection addresses to a boolean indicating if the collection is permitted for settlement.
- **Order and Contract Tracking**:
  - `matchedOrders`: A mapping from a contract ID (derived from the order hash) to the full `Order` struct details.
  - `boughtSellOrders`: A mapping from a sell order hash to the `SellOrder` struct details for positions that have been sold.
  - `canceledOrders`: A mapping from order hashes to a boolean indicating if the order has been canceled by the maker.
  - `canceledSellOrders`: A mapping from sell order hashes to a boolean indicating if the sell order has been canceled by the maker.
- **Position Ownership**:
  - `bulls`: A mapping from contract ID to the address of the current Bull position holder.
  - `bears`: A mapping from contract ID to the address of the current Bear position holder.
- **Lifecycle Status**:
  - `settledContracts`: A mapping from contract ID to a boolean indicating if the contract has been settled before expiry.
  - `reclaimedContracts`: A mapping from contract ID to a boolean indicating if the Bull has reclaimed funds after expiry.
- **Fee Management**:
  - `withdrawableFees`: A mapping from asset address to the accumulated fee amount owed to the protocol owner.
- **Nonce Management**:
  - `minimumValidNonce`: A mapping from user address to the minimum nonce required for valid buy/match orders.
  - `minimumValidNonceSell`: A mapping from user address to the minimum nonce required for valid sell orders.
- **Token Escrow**:
  - `withdrawableCollectionTokenId`: A nested mapping from collection address to token ID to the recipient address, used when ERC721 settlement fails and the token is held by the contract.

3. Functions

**Constructor**
- **Description**: Initializes the contract with the initial fee rate and the WETH address.
- **Caller**: Deployer.
- **State Changes**: Sets the `weth` address and calls `setFee` to initialize the `fee` variable.
- **Reverts**: Reverts if the fee is greater than 50 (via `setFee`).

**matchOrder(Order calldata order, bytes calldata signature)**
- **Description**: Matches a signed order with the caller, creating a new binary option contract. The caller becomes the counterparty (Taker) to the order maker (Maker).
- **Caller**: Any address (Taker).
- **Reverts**:
  - "INVALID_SIGNATURE": If the signature does not verify against the order hash and maker.
  - "EXPIRED_VALIDITY_TIME": If `order.validity` is not greater than the current block timestamp.
  - "ORDER_CANCELED": If the order hash is marked as canceled.
  - "INVALID_NONCE": If `order.nonce` is less than the maker's `minimumValidNonce`.
  - "INVALID_EXPIRY_TIME": If `order.expiry` is not greater than `order.validity`.
  - "INVALID_FEE": If `order.fee` is less than the current protocol `fee`.
  - "INVALID_ASSET": If `order.asset` is not in `allowedAsset`.
  - "INVALID_COLLECTION": If `order.collection` is not in `allowedCollection`.
  - "ORDER_ALREADY_MATCHED": If a Bull is already assigned to this order hash.
  - "INVALID_ETH_VALUE": If `msg.value` is provided but does not equal the calculated taker price.
  - "INCOMPATIBLE_ASSET_ETH_VALUE": If `msg.value` is provided but `order.asset` is not WETH.
- **State Changes**:
  - Calculates fees based on `order.collateral` and `order.premium` using the current `fee` rate. Adds total fees to `withdrawableFees[order.asset]`.
  - Determines Bull and Bear roles based on `order.isBull`. If `isBull` is true, the Maker is the Bull and the Caller is the Bear; otherwise, the Caller is the Bull and the Maker is the Bear.
  - Updates `bulls[contractId]` and `bears[contractId]`.
  - Transfers funds:
    - If `msg.value > 0`: Deposits ETH to WETH.
    - If `takerPrice > 0`: Transfers `takerPrice` of `order.asset` from Caller to Contract.
    - If `makerPrice > 0`: Transfers `makerPrice` of `order.asset` from Maker to Contract.
  - Stores the `order` in `matchedOrders[contractId]`.
- **Events**: Emits `MatchedOrder(orderHash, bull, bear, order)`.
- **Returns**: The `contractId` (uint conversion of the order hash).

**settleContract(Order calldata order, uint tokenId)**
- **Description**: Settles the contract before expiry. The Bear pays the Bull the sum of premium and collateral. The Bear transfers an ERC721 token to the Bull.
- **Caller**: The current Bear of the contract.
- **Reverts**:
  - "ONLY_BEAR": If `msg.sender` is not the Bear.
  - "EXPIRED_CONTRACT": If `block.timestamp` is not less than `order.expiry`.
  - "SETTLED_CONTRACT": If the contract is already marked as settled.
- **State Changes**:
  - Attempts to transfer the ERC721 `tokenId` from Bear to Bull.
  - If the direct transfer fails, transfers the token to the Contract and records the Bull in `withdrawableCollectionTokenId[collection][tokenId]`.
  - Transfers `order.premium + order.collateral` of `order.asset` from Contract to Bear (if amount > 0).
  - Sets `settledContracts[contractId]` to true.
- **Events**: Emits `SettledContract(orderHash, tokenId, order)`.

**reclaimContract(Order calldata order)**
- **Description**: Allows the Bull to reclaim funds after the contract has expired.
- **Caller**: Any address (typically the Bull).
- **Reverts**:
  - "NOT_EXPIRED_CONTRACT": If `block.timestamp` is not greater than `order.expiry`.
  - "SETTLED_CONTRACT": If the contract is already settled.
  - "RECLAIMED_CONTRACT": If the contract has already been reclaimed.
- **State Changes**:
  - Transfers `order.premium + order.collateral` of `order.asset` from Contract to Bull (if amount > 0).
  - Sets `reclaimedContracts[contractId]` to true.
- **Events**: Emits `ReclaimedContract(orderHash, order)`.

**withdrawToken(bytes32 orderHash, uint tokenId)**
- **Description**: Allows the recipient to withdraw an ERC721 token that was escrowed by the contract during a failed settlement transfer.
- **Caller**: The recipient recorded in `withdrawableCollectionTokenId`.
- **Reverts**: Reverts if the token is not found or transfer fails (implicit via SafeERC721).
- **State Changes**:
  - Transfers the ERC721 `tokenId` from Contract to the recipient.
  - Resets `withdrawableCollectionTokenId[collection][tokenId]` to the zero address.
- **Events**: Emits `WithdrawnToken(orderHash, tokenId, recipient)`.

**buyPosition(SellOrder calldata sellOrder, bytes calldata signature)**
- **Description**: Allows a user to buy an open position from a maker via a signed sell order.
- **Caller**: Any address (Buyer).
- **Reverts**:
  - "INVALID_SIGNATURE": If the signature does not verify.
  - "MAKER_NOT_BULL": If `sellOrder.isBull` is true but the maker is not the current Bull.
  - "RECLAIMED_CONTRACT": If `sellOrder.isBull` is true and the contract has been reclaimed.
  - "MAKER_NOT_BEAR": If `sellOrder.isBull` is false but the maker is not the current Bear.
  - "CONTRACT_EXPIRED": If `sellOrder.isBull` is false and the contract has expired.
  - "SELL_ORDER_ALREADY_BOUGHT": If the sell order has already been executed.
  - "SELL_ORDER_CANCELED": If the sell order is marked as canceled.
  - "INVALID_START_TIME": If `block.timestamp` is less than `sellOrder.start`.
  - "SELL_ORDER_EXPIRED": If `block.timestamp` is greater than `sellOrder.end`.
  - "SETTLED_CONTRACT": If the underlying contract is already settled.
  - "INVALID_NONCE": If `sellOrder.nonce` is less than the maker's `minimumValidNonceSell`.
  - "INVALID_ASSET": If `sellOrder.asset` is not allowed.
  - "INVALID_BUYER": If the buyer is not in the `sellOrder.whitelist` (if whitelist is not empty).
  - "INVALID_ETH_VALUE": If `msg.value` is provided but less than `sellOrder.price`.
  - "INCOMPATIBLE_ASSET_ETH_VALUE": If `msg.value` is provided but `sellOrder.asset` is not WETH.
- **State Changes**:
  - Transfers payment:
    - If `msg.value > 0`: Deposits ETH to WETH, then transfers `msg.value` of WETH to the Maker.
    - Else if `sellOrder.price > 0`: Transfers `sellOrder.price` of `sellOrder.asset` from Buyer to Maker.
  - Updates `bulls[contractId]` or `bears[contractId]` to `msg.sender` based on `sellOrder.isBull`.
  - Stores the `sellOrder` in `boughtSellOrders[sellOrderHash]`.
- **Events**: Emits `SoldPosition(sellOrderHash, sellOrder, orderHash, order, msg.sender)`.
- **Returns**: The `sellOrderId` (uint conversion of the sell order hash).

**transferPosition(bytes32 orderHash, bool isBull, address recipient)**
- **Description**: Transfers the ownership of a Bull or Bear position to a new address.
- **Caller**: The current holder of the position (Bull or Bear).
- **Reverts**:
  - "SENDER_NOT_BULL": If `isBull` is true but `msg.sender` is not the Bull.
  - "SENDER_NOT_BEAR": If `isBull` is false but `msg.sender` is not the Bear.
- **State Changes**:
  - Updates `bulls[contractId]` or `bears[contractId]` to `recipient`.
- **Events**: Emits `TransferedPosition(orderHash, isBull, recipient)`.

**batchMatchOrders(Order[] calldata orders, bytes[] calldata signatures)**
- **Description**: Matches multiple orders in a single transaction.
- **Caller**: Any address.
- **Reverts**:
  - "INVALID_ORDERS_COUNT": If the length of `orders` does not match `signatures`.
  - Any revert from `matchOrder` for individual orders.
- **State Changes**: Iterates and executes `matchOrder` for each pair.
- **Returns**: An array of `contractIds`.

**batchSettleContracts(Order[] calldata orders, uint[] calldata tokenIds)**
- **Description**: Settles multiple contracts in a single transaction.
- **Caller**: Any address (must be the Bear for each contract).
- **Reverts**:
  - "INVALID_ORDERS_COUNT": If the length of `orders` does not match `tokenIds`.
  - Any revert from `settleContract` for individual orders.
- **State Changes**: Iterates and executes `settleContract` for each pair.

**batchReclaimContracts(Order[] calldata orders)**
- **Description**: Reclaims multiple expired contracts in a single transaction.
- **Caller**: Any address.
- **Reverts**: Any revert from `reclaimContract` for individual orders.
- **State Changes**: Iterates and executes `reclaimContract` for each order.

**cancelOrder(Order memory order)**
- **Description**: Cancels a pending order.
- **Caller**: The order maker.
- **Reverts**:
  - "NOT_SIGNER": If `msg.sender` is not the maker.
  - "ALREADY_CANCELED": If the order is already canceled.
  - "ORDER_MATCHED": If the order has already been matched (Bull is not zero).
- **State Changes**: Sets `canceledOrders[orderHash]` to true.
- **Events**: Emits `CanceledOrder(orderHash, order)`.

**cancelSellOrder(SellOrder memory sellOrder)**
- **Description**: Cancels a pending sell order.
- **Caller**: The sell order maker.
- **Reverts**:
  - "NOT_SIGNER": If `msg.sender` is not the maker.
  - "ALREADY_CANCELED": If the sell order is already canceled.
  - "POSITION_SOLD": If the sell order has already been bought.
- **State Changes**: Sets `canceledSellOrders[sellOrderHash]` to true.
- **Events**: Emits `CanceledSellOrder(sellOrderHash, sellOrder)`.

**setMinimumValidNonce(uint _minimumValidNonce)**
- **Description**: Updates the minimum nonce required for the caller's buy/match orders.
- **Caller**: Any address.
- **Reverts**:
  - "NONCE_TOO_LOW": If `_minimumValidNonce` is not greater than the current `minimumValidNonce[msg.sender]`.
- **State Changes**: Updates `minimumValidNonce[msg.sender]`.
- **Events**: Emits `UpdatedMinimumValidNonce(msg.sender, _minimumValidNonce)`.

**setMinimumValidNonceSell(uint _minimumValidNonceSell)**
- **Description**: Updates the minimum nonce required for the caller's sell orders.
- **Caller**: Any address.
- **Reverts**:
  - "NONCE_TOO_LOW": If `_minimumValidNonceSell` is not greater than the current `minimumValidNonceSell[msg.sender]`.
- **State Changes**: Updates `minimumValidNonceSell[msg.sender]`.
- **Events**: Emits `UpdatedMinimumValidNonceSell(msg.sender, _minimumValidNonceSell)`.

**setAllowedCollection(address collection, bool allowed)**
- **Description**: Whitelists or blacklists an ERC721 collection.
- **Caller**: Owner only.
- **State Changes**: Updates `allowedCollection[collection]`.
- **Events**: Emits `AllowCollection(collection, allowed)`.

**setAllowedAsset(address asset, bool allowed)**
- **Description**: Whitelists or blacklists an ERC20 asset.
- **Caller**: Owner only.
- **State Changes**: Updates `allowedAsset[asset]`.
- **Events**: Emits `AllowAsset(asset, allowed)`.

**setFee(uint16 _fee)**
- **Description**: Updates the protocol fee rate.
- **Caller**: Owner only.
- **Reverts**:
  - "INVALID_FEE_RATE": If `_fee` is greater than 50.
- **State Changes**: Updates `fee`.
- **Events**: Emits `UpdatedFee(_fee)`.

**withdrawFees(address asset, address recipient)**
- **Description**: Withdraws accumulated fees for a specific asset.
- **Caller**: Owner only.
- **State Changes**:
  - Transfers `withdrawableFees[asset]` to `recipient`.
  - Resets `withdrawableFees[asset]` to 0.
- **Events**: Emits `WithdrawnFees(asset, amount)`.

**hashOrder(Order memory order)**
- **Description**: Computes the EIP-712 hash for an Order struct.
- **Returns**: The bytes32 hash.

**hashSellOrder(SellOrder memory sellOrder)**
- **Description**: Computes the EIP-712 hash for a SellOrder struct.
- **Returns**: The bytes32 hash.

**isValidSignature(address signer, bytes32 orderHash, bytes calldata signature)**
- **Description**: Verifies if a signature is valid for a given signer and hash.
- **Returns**: Boolean.

**domainSeparatorV4()**
- **Description**: Returns the EIP-712 domain separator.
- **Returns**: The bytes32 domain separator.

**isWhitelisted(address[] memory whitelist, address buyer)**
- **Description**: Checks if a buyer is in a whitelist array.
- **Returns**: Boolean.

**checkIsValidOrder(Order calldata order, bytes32 orderHash, bytes calldata signature)**
- **Description**: Internal validation logic for matching orders.
- **Reverts**: See `matchOrder` reverts.

**checkIsValidSellOrder(SellOrder calldata sellOrder, bytes32 sellOrderHash, Order memory order, bytes32 orderHash, bytes calldata signature)**
- **Description**: Internal validation logic for buying positions.
- **Reverts**: See `buyPosition` reverts.

4. Math Details
- **Fee Calculation**: Fees are calculated as `(amount * fee) / 1000`. This implies the `fee` variable is in basis points where 1000 equals 100%. For example, a fee of 10 represents 1%.
- **Rounding**: Integer division is used, which truncates the result (rounds down).
- **Overflow**: The contract uses Solidity 0.8.4+, which includes built-in overflow checks. All arithmetic operations will revert if they result in an overflow.
- **Decimals**: The contract assumes standard ERC20 decimals (18) for assets unless specified otherwise by the asset itself. It does not perform any decimal normalization; it treats the raw uint values as the amount.

5. Interactions with Other Contracts
- **WETH**: The contract interacts with the WETH contract to deposit ETH when `msg.value` is provided. It calls `WETH(weth).deposit{value: msg.value}()`.
- **ERC20 Tokens**: The contract uses `SafeERC20` to transfer ERC20 tokens. It calls `safeTransferFrom` to pull funds from users and `safeTransfer` to push funds to users.
- **ERC721 Tokens**: The contract uses `SafeERC721` (via `ERC721TokenReceiver` and `IERC721`) to transfer NFTs. It calls `safeTransferFrom` to move tokens between users or to the contract.
- **ECDSA**: The contract uses the `ECDSA` library to recover signers from signatures.
- **EIP712**: The contract uses the `EIP712` library to generate typed data hashes for orders and sell orders.