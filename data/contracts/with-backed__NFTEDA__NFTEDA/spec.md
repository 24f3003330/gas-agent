1. Purpose of the Contract
The `NFTEDA` contract is an abstract base contract that implements the core logic for English Dutch Auctions (EDA) of NFTs. It defines the mechanism for calculating the current price of an NFT based on a time-based decay curve and manages the lifecycle of auctions, including their creation and finalization. It ensures that NFTs are only sold when the current auction price is at or below a maximum price specified by the buyer.

2. State
The contract itself does not define concrete storage variables for auction data, as it is abstract. However, it relies on the following state concepts which must be implemented by the concrete contract inheriting from it:
*   **Auction Start Times:** A mapping or storage structure that associates a unique auction ID with the Unix timestamp at which the auction began. A value of zero indicates that no auction exists for that ID.
*   **NFT Ownership:** The contract assumes that the NFT being auctioned is already held by the contract instance (i.e., the contract is the owner of the NFT token).

3. Functions and Modifiers

**Constructor**
There is no constructor defined in this abstract contract.

**Public/External Functions**

*   **`auctionCurrentPrice(INFTEDA.Auction calldata auction) returns (uint256)`**
    *   **Description:** Calculates and returns the current price of the specified auction.
    *   **Caller:** Any address.
    *   **Revert Conditions:**
        *   Reverts with custom error `InvalidAuction()` if the auction does not exist (i.e., the stored start time for the derived auction ID is zero).
    *   **State Changes:** None (view function).
    *   **Events:** None.
    *   **Return Value:** The current price of the NFT in the auction, calculated using the internal price calculation logic.
    *   **Edge Cases:** If the auction has not started or has been cleared, it reverts.

*   **`auctionID(INFTEDA.Auction memory auction) returns (uint256)`**
    *   **Description:** Generates a unique identifier for an auction based on its parameters.
    *   **Caller:** Any address.
    *   **Revert Conditions:** None.
    *   **State Changes:** None (pure function).
    *   **Events:** None.
    *   **Return Value:** A `uint256` derived from the Keccak-256 hash of the ABI-encoded auction struct.
    *   **Edge Cases:** None.

*   **`auctionStartTime(uint256 id) returns (uint256)`**
    *   **Description:** Returns the start timestamp for a specific auction ID.
    *   **Caller:** Any address.
    *   **Revert Conditions:** None.
    *   **State Changes:** None (view function).
    *   **Events:** None.
    *   **Return Value:** The Unix timestamp when the auction started, or 0 if the auction does not exist.
    *   **Edge Cases:** None.

**Internal Functions**

*   **`_startAuction(INFTEDA.Auction memory auction) returns (uint256 id)`**
    *   **Description:** Initializes a new auction for an NFT. It assumes the NFT is already owned by the contract.
    *   **Caller:** Internal only (must be called by a concrete contract).
    *   **Revert Conditions:**
        *   Reverts with custom error `AuctionExists()` if an auction with the same ID already has a non-zero start time.
    *   **State Changes:**
        *   Sets the start time for the derived auction ID to the current block timestamp (via `_setAuctionStartTime`).
    *   **Events:**
        *   Emits `StartAuction` with arguments: `id` (auction ID), `auctionAssetID` (NFT token ID), `auctionAssetContract` (NFT contract address), `nftOwner` (original owner), `perPeriodDecayPercentWad` (decay rate), `secondsInPeriod` (time step), `startPrice` (initial price), and `paymentAsset` (ERC20 token address).
    *   **Return Value:** The unique ID of the newly created auction.
    *   **Edge Cases:** Fails if the auction ID is already in use.

*   **`_purchaseNFT(INFTEDA.Auction memory auction, uint256 maxPrice, address sendTo) returns (uint256 price)`**
    *   **Description:** Executes the purchase of the NFT in the specified auction.
    *   **Caller:** Internal only (must be called by a concrete contract, typically within a public function that handles payment).
    *   **Revert Conditions:**
        *   Reverts with custom error `InvalidAuction()` if the auction does not exist (start time is zero).
        *   Reverts with custom error `MaxPriceTooLow(uint256 currentPrice, uint256 maxPrice)` if the calculated current price is strictly greater than the `maxPrice` provided by the buyer.
        *   Reverts if the ERC20 `transferFrom` fails (e.g., insufficient balance or allowance).
        *   Reverts if the ERC721 `safeTransferFrom` fails (e.g., contract does not support ERC721).
    *   **State Changes:**
        *   Clears the auction state for the derived ID (via `_clearAuctionState`).
        *   Transfers the NFT from the contract to the `sendTo` address.
        *   Transfers the payment amount (`price`) from `msg.sender` to the contract using the `paymentAsset` ERC20 token.
    *   **Events:**
        *   Emits `EndAuction` with arguments: `id` (auction ID) and `price` (final sale price).
    *   **Return Value:** The final price paid for the NFT.
    *   **Edge Cases:** The price is calculated at the moment of execution. If the price has decayed below `maxPrice`, the transaction succeeds.

*   **`_setAuctionStartTime(uint256 id)`**
    *   **Description:** Abstract function that must be implemented by the concrete contract to store the start time of an auction.
    *   **Caller:** Internal only.
    *   **Revert Conditions:** Depends on implementation.
    *   **State Changes:** Stores the current block timestamp for the given ID.
    *   **Events:** None.
    *   **Return Value:** None.

*   **`_clearAuctionState(uint256 id)`**
    *   **Description:** Abstract function that must be implemented by the concrete contract to remove or reset the state associated with an auction ID.
    *   **Caller:** Internal only.
    *   **Revert Conditions:** Depends on implementation.
    *   **State Changes:** Removes the start time or marks the auction as inactive for the given ID.
    *   **Events:** None.
    *   **Return Value:** None.

*   **`_auctionCurrentPrice(uint256 id, uint256 startTime, INFTEDA.Auction memory auction) returns (uint256)`**
    *   **Description:** Calculates the current price of an auction given its start time and parameters.
    *   **Caller:** Internal only.
    *   **Revert Conditions:** None (pure calculation).
    *   **State Changes:** None (view function).
    *   **Events:** None.
    *   **Return Value:** The current price calculated by the `EDAPrice` library.
    *   **Edge Cases:** None.

4. Math Details
*   **Price Calculation:** The current price is determined by the `EDAPrice.currentPrice` library function. This function takes the `startPrice`, the elapsed time (`block.timestamp - startTime`), the `secondsInPeriod`, and the `perPeriodDecayPercentWad`.
*   **Decay Mechanism:** The price decays over time. The `perPeriodDecayPercentWad` represents the percentage decrease per period in WAD format (10^18). The exact rounding behavior (floor vs. round) is defined by the `EDAPrice` library, which is not provided in this snippet, but standard EDA implementations typically floor the price to ensure it does not exceed the calculated value.
*   **Overflow:** The contract uses Solidity 0.8.0+, which includes built-in overflow checks. The `SafeCast` library is imported but not explicitly used in the visible code, suggesting it may be used in the concrete implementation or the `EDAPrice` library.
*   **Decimals:** The `paymentAsset` is an ERC20 token, so the price is in the token's native decimal units. The `startPrice` and `maxPrice` must be provided in these same units.

5. Interactions with Other Contracts
*   **ERC721 (`auctionAssetContract`):** The contract calls `safeTransferFrom` to transfer the NFT from itself to the buyer. It assumes it is the current owner of the NFT.
*   **ERC20 (`paymentAsset`):** The contract calls `transferFrom` to pull the payment from the buyer (`msg.sender`) to the contract. It requires the buyer to have approved the contract for the payment amount.
*   **`EDAPrice` Library:** Used to calculate the current price based on the auction parameters and elapsed time.
*   **`INFTEDA` Interface:** The contract implements this interface, defining the structure of the `Auction` struct and the required functions.