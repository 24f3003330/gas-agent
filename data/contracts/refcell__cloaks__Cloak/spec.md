1. Purpose of the Contract

The `Cloak` contract is an abstract, extensible ERC721 implementation that incorporates a built-in commit-reveal scheme for determining mint eligibility and pricing. It allows users to commit to a hidden appraisal value, reveal it to contribute to a rolling statistical mean and variance, and subsequently mint tokens if their appraisal falls within a calculated price band. The contract manages deposits, enforces phase-based access control, and handles token transfers and approvals according to standard ERC721 rules.

2. State Variables

The contract maintains the following state:

*   **Metadata:**
    *   `name`: A string representing the token name.
    *   `symbol`: A string representing the token symbol.
*   **Immutable Configuration:**
    *   `depositAmount`: The required deposit amount for committing.
    *   `minPrice`: The minimum price floor for minting.
    *   `commitStart`: The timestamp when the commit phase begins.
    *   `revealStart`: The timestamp when the reveal phase begins (and commit phase ends).
    *   `mintStart`: The timestamp when the mint phase begins (and reveal phase ends).
    *   `depositToken`: The address of the ERC20 token used for deposits, or the zero address if native currency is used.
    *   `flex`: A scaling factor used to determine the width of the acceptable price band based on standard deviation.
*   **Commit-Reveal Statistics:**
    *   `rollingVariance`: A uint256 representing the rolling variance of revealed appraisals.
    *   `count`: A uint256 representing the number of successful reveals processed.
    *   `resultPrice`: A uint256 representing the rolling mean (cumulative sum divided by count) of revealed appraisals.
    *   `totalSupply`: A uint256 representing the total number of tokens minted.
*   **User Commitments and Reveals:**
    *   `commits`: A mapping from user address to a bytes32 commitment hash.
    *   `reveals`: A mapping from user address to their revealed appraisal value (uint256).
*   **ERC721 Ownership and Approvals:**
    *   `balanceOf`: A mapping from owner address to their token balance.
    *   `ownerOf`: A mapping from token ID to owner address.
    *   `getApproved`: A mapping from token ID to the specific approved spender address.
    *   `isApprovedForAll`: A nested mapping from owner address to operator address, indicating boolean approval for all tokens.
*   **Constants:**
    *   `OUTLIER_FLEX`: A constant uint256 set to 5, used as a multiplier for outlier penalties.

3. Functions and Modifiers

**Constructor**
*   **Parameters:** `_name`, `_symbol`, `_depositAmount`, `_minPrice`, `_commitStart`, `_revealStart`, `_mintStart`, `_depositToken`, `_flex`.
*   **Action:** Initializes the `name`, `symbol`, and all immutable variables (`depositAmount`, `minPrice`, `commitStart`, `revealStart`, `mintStart`, `depositToken`, `flex`) with the provided arguments.
*   **Reverts:** None.
*   **Events:** None.

**Commit Logic**

*   **`commit(bytes32 commitment)`**
    *   **Visibility:** External, Payable.
    *   **Caller:** Any address.
    *   **Reverts:**
        *   `InsufficientDeposit()`: If `depositToken` is the zero address and `msg.value` is less than `depositAmount`.
        *   `WrongPhase()`: If `block.timestamp` is less than `commitStart` or greater than or equal to `revealStart`.
    *   **State Changes:**
        *   If `depositToken` is not the zero address, it calls `transferFrom` on the ERC20 token to move `depositAmount` from `msg.sender` to the contract.
        *   Sets `commits[msg.sender]` to the provided `commitment` hash.
    *   **Events:** Emits `Commit(msg.sender)`.
    *   **Return Values:** None.

*   **`reveal(uint256 appraisal, bytes32 blindingFactor)`**
    *   **Visibility:** External.
    *   **Caller:** Any address.
    *   **Reverts:**
        *   `WrongPhase()`: If `block.timestamp` is less than `revealStart` or greater than or equal to `mintStart`.
        *   `InvalidHash()`: If the keccak256 hash of the packed `msg.sender`, `appraisal`, and `blindingFactor` does not match the stored `commits[msg.sender]`.
    *   **State Changes:**
        *   Deletes `commits[msg.sender]`.
        *   Sets `reveals[msg.sender]` to `appraisal`.
        *   Updates statistical variables:
            *   If `count` is 0, sets `resultPrice` to `appraisal`.
            *   If `count` is greater than 0, calculates the new mean (`newResultPrice`) and updates `rollingVariance` using an incremental variance formula. Specifically, it calculates the difference between the old mean and new mean, squares it, multiplies by `count`, adds the previous variance scaled by `count`, and adds the square of the difference between the new appraisal and the new mean. The sum is divided by `count + 1`.
            *   Increments `count` by 1.
    *   **Events:** Emits `Reveal(msg.sender, appraisal)`.
    *   **Return Values:** None.

**Mint Logic**

*   **`mint()`**
    *   **Visibility:** External, Payable.
    *   **Caller:** Any address.
    *   **Reverts:**
        *   `WrongPhase()`: If `block.timestamp` is less than `mintStart`.
        *   `InsufficientValue()`: If `depositToken` is the zero address and `msg.value` is less than the `finalValue` (which is `resultPrice` unless `resultPrice` is less than `minPrice`, in which case it is `minPrice`).
        *   `InvalidAction()`: If `reveals[msg.sender]` is 0 (user has not revealed).
        *   `InsufficientPrice()`: If the user's `senderAppraisal` is outside the range `[resultPrice - flex * stdDev, resultPrice + flex * stdDev]`, where `stdDev` is the square root of `rollingVariance`.
    *   **State Changes:**
        *   Deletes `reveals[msg.sender]`.
        *   If `depositToken` is the zero address, sends `depositAmount` in native currency back to `msg.sender`.
        *   If `depositToken` is not the zero address, transfers `depositAmount` of the ERC20 token back to `msg.sender`.
        *   Calls internal `_mint` to mint a new token with ID `totalSupply` to `msg.sender`, then increments `totalSupply`.
    *   **Events:** Emits `Transfer(address(0), msg.sender, tokenId)` via `_mint`.
    *   **Return Values:** None.

*   **`forgo()`**
    *   **Visibility:** External.
    *   **Caller:** Any address.
    *   **Reverts:**
        *   `WrongPhase()`: If `block.timestamp` is less than `mintStart`.
        *   `InvalidAction()`: If `reveals[msg.sender]` is 0.
    *   **State Changes:**
        *   Calculates a `lossPenalty`.
            *   Calculates `stdDev` as the square root of `rollingVariance`.
            *   Calculates `diff` as the absolute difference between `senderAppraisal` and `resultPrice`.
            *   If `stdDev` is not 0 and `senderAppraisal` is within the flex band, `lossPenalty` is initially set to `(diff / stdDev) * depositAmount / 100`.
            *   If `stdDev` is not 0, an additional penalty is added: `OUTLIER_FLEX * (diff / stdDev) * depositAmount / 100`.
        *   Calculates `amountTransfer` as `depositAmount - lossPenalty`. Note: If `lossPenalty` exceeds `depositAmount`, this will revert due to underflow (Solidity 0.8+ behavior), effectively confiscating the full deposit.
        *   Deletes `reveals[msg.sender]`.
        *   If `depositToken` is the zero address, sends `amountTransfer` in native currency to `msg.sender`.
        *   If `depositToken` is not the zero address, transfers `amountTransfer` of the ERC20 token to `msg.sender`.
    *   **Events:** None.
    *   **Return Values:** None.

*   **`lostReveal()`**
    *   **Visibility:** External.
    *   **Caller:** Any address.
    *   **Reverts:**
        *   `WrongPhase()`: If `block.timestamp` is less than `mintStart`.
        *   `InvalidAction()`: If `reveals[msg.sender]` is not 0 OR if `commits[msg.sender]` is 0. This function is intended for users who committed but did not reveal.
    *   **State Changes:**
        *   Deletes `commits[msg.sender]`.
        *   Calculates `lossyDeposit` as `depositAmount - (depositAmount * 5000 / 10000)`, which is 50% of the deposit.
        *   If `depositToken` is the zero address, sends `lossyDeposit` in native currency to `msg.sender`.
        *   If `depositToken` is not the zero address, transfers `lossyDeposit` of the ERC20 token to `msg.sender`.
    *   **Events:** None.
    *   **Return Values:** None.

*   **`canMint()`**
    *   **Visibility:** External, View.
    *   **Caller:** Any address.
    *   **Reverts:** None.
    *   **State Changes:** None.
    *   **Events:** None.
    *   **Return Values:** Returns a boolean `mintable`. It is true if `reveals[msg.sender]` is within the range `[resultPrice - flex * stdDev, resultPrice + flex * stdDev]`.

**ERC721 Logic**

*   **`approve(address spender, uint256 id)`**
    *   **Visibility:** Public, Virtual.
    *   **Caller:** Token owner or approved operator.
    *   **Reverts:**
        *   `NotAuthorized()`: If `msg.sender` is not the owner of `id` and is not an approved operator for the owner.
    *   **State Changes:**
        *   Sets `getApproved[id]` to `spender`.
    *   **Events:** Emits `Approval(owner, spender, id)`.
    *   **Return Values:** None.

*   **`setApprovalForAll(address operator, bool approved)`**
    *   **Visibility:** Public, Virtual.
    *   **Caller:** Any address (sets approval for their own tokens).
    *   **Reverts:** None.
    *   **State Changes:**
        *   Sets `isApprovedForAll[msg.sender][operator]` to `approved`.
    *   **Events:** Emits `ApprovalForAll(msg.sender, operator, approved)`.
    *   **Return Values:** None.

*   **`transferFrom(address from, address to, uint256 id)`**
    *   **Visibility:** Public, Virtual.
    *   **Caller:** Token owner, approved spender, or approved operator.
    *   **Reverts:**
        *   `WrongFrom()`: If `from` does not match `ownerOf[id]`.
        *   `InvalidRecipient()`: If `to` is the zero address.
        *   `NotAuthorized()`: If `msg.sender` is not `from`, not `getApproved[id]`, and not an approved operator for `from`.
    *   **State Changes:**
        *   Decrements `balanceOf[from]` by 1.
        *   Increments `balanceOf[to]` by 1.
        *   Sets `ownerOf[id]` to `to`.
        *   Deletes `getApproved[id]`.
    *   **Events:** Emits `Transfer(from, to, id)`.
    *   **Return Values:** None.

*   **`safeTransferFrom(address from, address to, uint256 id)`**
    *   **Visibility:** Public, Virtual.
    *   **Caller:** Same as `transferFrom`.
    *   **Reverts:**
        *   Inherits reverts from `transferFrom`.
        *   `UnsafeRecipient()`: If `to` has code and does not return the correct selector for `onERC721Received`.
    *   **State Changes:** Same as `transferFrom`.
    *   **Events:** Same as `transferFrom`.
    *   **Return Values:** None.

*   **`safeTransferFrom(address from, address to, uint256 id, bytes memory data)`**
    *   **Visibility:** Public, Virtual.
    *   **Caller:** Same as `transferFrom`.
    *   **Reverts:**
        *   Inherits reverts from `transferFrom`.
        *   `UnsafeRecipient()`: If `to` has code and does not return the correct selector for `onERC721Received` with the provided `data`.
    *   **State Changes:** Same as `transferFrom`.
    *   **Events:** Same as `transferFrom`.
    *   **Return Values:** None.

**ERC165 Logic**

*   **`supportsInterface(bytes4 interfaceId)`**
    *   **Visibility:** Public, Pure, Virtual.
    *   **Caller:** Any address.
    *   **Reverts:** None.
    *   **State Changes:** None.
    *   **Events:** None.
    *   **Return Values:** Returns true if `interfaceId` is `0x01ffc9a7` (ERC165), `0x80ac58cd` (ERC721), or `0x5b5e139f` (ERC721Metadata). Otherwise, returns false.

**Internal Functions**

*   **`_mint(address to, uint256 id)`**
    *   **Visibility:** Internal, Virtual.
    *   **Reverts:**
        *   `InvalidRecipient()`: If `to` is the zero address.
        *   `AlreadyMinted()`: If `ownerOf[id]` is not the zero address.
    *   **State Changes:**
        *   Increments `balanceOf[to]` by 1.
        *   Sets `ownerOf[id]` to `to`.
    *   **Events:** Emits `Transfer(address(0), to, id)`.
    *   **Return Values:** None.

*   **`_burn(uint256 id)`**
    *   **Visibility:** Internal, Virtual.
    *   **Reverts:**
        *   `NotMinted()`: If `ownerOf[id]` is the zero address.
    *   **State Changes:**
        *   Decrements `balanceOf[owner]` by 1.
        *   Deletes `ownerOf[id]`.
        *   Deletes `getApproved[id]`.
    *   **Events:** Emits `Transfer(owner, address(0), id)`.
    *   **Return Values:** None.

*   **`_safeMint(address to, uint256 id)`**
    *   **Visibility:** Internal, Virtual.
    *   **Reverts:**
        *   Inherits reverts from `_mint`.
        *   `UnsafeRecipient()`: If `to` has code and does not return the correct selector for `onERC721Received`.
    *   **State Changes:** Same as `_mint`.
    *   **Events:** Same as `_mint`.
    *   **Return Values:** None.

*   **`_safeMint(address to, uint256 id, bytes memory data)`**
    *   **Visibility:** Internal, Virtual.
    *   **Reverts:**
        *   Inherits reverts from `_mint`.
        *   `UnsafeRecipient()`: If `to` has code and does not return the correct selector for `onERC721Received` with the provided `data`.
    *   **State Changes:** Same as `_mint`.
    *   **Events:** Same as `_mint`.
    *   **Return Values:** None.

4. Math Details

*   **Rounding:** All divisions in the variance calculation and penalty calculations use integer division, which truncates towards zero (floor for positive numbers).
*   **Variance Calculation:** The contract uses an incremental algorithm to update the rolling variance. The formula involves:
    1.  Calculating the new mean: `(count * oldMean + newAppraisal) / (count + 1)`.
    2.  Calculating the deviation update term: `count * (oldMean - newMean)^2`.
    3.  Calculating the update term: `(newAppraisal - newMean)^2`.
    4.  New Variance: `(deviationUpdate + count * oldVariance + updateTerm) / (count + 1)`.
*   **Standard Deviation:** Calculated using `FixedPointMathLib.sqrt(rollingVariance)`. This library typically uses fixed-point arithmetic to provide a more precise square root than simple integer square root, though the exact precision depends on the library implementation (usually 18 decimals).
*   **Price Band:** The acceptable range for minting is `[resultPrice - flex * stdDev, resultPrice + flex * stdDev]`.
*   **Penalties:**
    *   **Forgo Penalty:** If the user's appraisal is within the band, the penalty is `(diff / stdDev) * depositAmount / 100`. Additionally, an outlier penalty is always added if `stdDev != 0`: `5 * (diff / stdDev) * depositAmount / 100`. The total penalty is subtracted from the deposit. If the penalty exceeds the deposit, the transaction reverts, and the user loses the full deposit.
    *   **Lost Reveal Penalty:** A flat 50% penalty is applied to the deposit.
*   **Decimals:** The contract assumes standard 18-decimal precision for ERC20 tokens and native currency. The `FixedPointMathLib` handles square roots with high precision.

5. Interactions with Other Contracts

*   **IERC20:** The contract interacts with an ERC20 token specified by `depositToken`. It calls `transferFrom` to pull deposits during `commit` and `mint`, and `transfer` to return deposits during `mint`, `forgo`, and `lostReveal`.
*   **IERC721TokenReceiver:** The contract calls `onERC721Received` on the recipient address during `safeTransferFrom` and `_safeMint` to ensure the recipient can handle ERC721 tokens. If the recipient is a contract, it must implement this function and return the correct selector.
*   **FixedPointMathLib:** The contract imports and uses `FixedPointMathLib.sqrt` to calculate the standard deviation from the rolling variance.