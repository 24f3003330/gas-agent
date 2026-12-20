1. Purpose of the Contract
The TCKO contract is an ERC20 token representing a share of the KimlikDAO treasury and voting rights for treasury investment decisions. It enforces a hard supply cap of 100 million tokens distributed over five rounds, with specific lockup schedules for different distribution phases. Additionally, it implements a gas-efficient snapshot mechanism allowing for three concurrent voting polls by packing historical balance data into the same storage slot as the current balance.

2. State Variables
The contract maintains the following state:
- `totalSupply`: The total number of TCKOs currently in existence (unlocked plus locked).
- `totalMinted`: The cumulative number of TCKOs ever minted, including those subsequently burned via redemption.
- `balances`: A mapping from address to a packed 256-bit integer. The lower 48 bits store the current unlocked balance. The upper bits store up to three historical snapshots (each 48 bits) and three corresponding tick markers (24, 20, and 20 bits respectively) used to determine if a snapshot is valid for that account.
- `allowance`: A standard ERC20 mapping from owner to spender to allowed amount.
- `nonces`: A mapping from address to a uint256, used for EIP-2612 permit signatures.
- `distroStage`: An enum value (0-7) indicating the current phase of the token distribution.
- `presale2Contract`: The address of the contract authorized to mint tokens during the Presale2 stage.
- `tick`: A global 256-bit integer storing the current tick markers for the three snapshot slots.

3. Functions

Constructor
There is no explicit constructor in the provided code snippet, implying default initialization where all state variables are zero.

name()
- Description: Returns the token name.
- Access: Public, pure.
- Returns: The string "KimlikDAO Tokeni".

symbol()
- Description: Returns the token symbol.
- Access: Public, pure.
- Returns: The string "TCKO".

decimals()
- Description: Returns the number of decimal places.
- Access: Public, pure.
- Returns: 6.

maxSupply()
- Description: Returns the maximum total supply.
- Access: Public, pure.
- Returns: 100,000,000 * 10^6.

circulatingSupply()
- Description: Returns the total supply minus the locked tokens held by the KilitliTCKO contract.
- Access: Public, view.
- Returns: `totalSupply` minus the lower 48 bits of `balances[TCKOK]`.

supplyCap()
- Description: Calculates the maximum number of tokens that can be minted at the current distribution stage.
- Access: Public, view.
- Logic: Computes `20,000,000 * 10^6 * (distroStage / 2 + (distroStage == 0 ? 1 : 2))`.
- Returns: The calculated cap.

balanceOf(account)
- Description: Returns the current unlocked balance of an account.
- Access: Public, view.
- Returns: The lower 48 bits of `balances[account]`.

transfer(to, amount)
- Description: Transfers tokens from the caller to `to`. If `to` is the DAO Treasury address (`DAO_KASASI`), it triggers a redemption.
- Access: External.
- Reverts:
  - If `to` is the zero address.
  - If `to` is the TCKO contract address itself.
  - If `to` is the `TCKOK` (KilitliTCKO) contract address.
  - If `amount` exceeds the caller's current unlocked balance (lower 48 bits of `balances[msg.sender]`).
- State Changes:
  - Decreases the caller's balance by `amount`.
  - If `to` is `DAO_KASASI`: Decreases `totalSupply` by `amount` and calls `redeem` on the DAO Treasury contract.
  - If `to` is not `DAO_KASASI`: Increases `to`'s balance by `amount`.
- Events: Emits `Transfer(msg.sender, to, amount)`.
- Returns: True.

transferFrom(from, to, amount)
- Description: Transfers tokens from `from` to `to` using the caller's allowance. Supports redemption if `to` is `DAO_KASASI`.
- Access: External.
- Reverts:
  - If `to` is the zero address, the TCKO contract address, or the `TCKOK` contract address.
  - If the caller's allowance for `from` is less than `amount` (unless allowance is max uint256).
  - If `from`'s current unlocked balance is less than `amount`.
- State Changes:
  - Decreases `allowance[from][msg.sender]` by `amount` (unless allowance was max uint256).
  - Decreases `from`'s balance by `amount`.
  - If `to` is `DAO_KASASI`: Decreases `totalSupply` by `amount` and calls `redeem` on the DAO Treasury contract.
  - If `to` is not `DAO_KASASI`: Increases `to`'s balance by `amount`.
- Events: Emits `Transfer(from, to, amount)`.
- Returns: True.

approve(spender, amount)
- Description: Sets the allowance for a spender.
- Access: External.
- State Changes: Sets `allowance[msg.sender][spender]` to `amount`.
- Events: Emits `Approval(msg.sender, spender, amount)`.
- Returns: True.

increaseAllowance(spender, addedAmount)
- Description: Increases the allowance for a spender.
- Access: External.
- Reverts: If the new allowance overflows uint256.
- State Changes: Adds `addedAmount` to `allowance[msg.sender][spender]`.
- Events: Emits `Approval(msg.sender, spender, newAmount)`.
- Returns: True.

decreaseAllowance(spender, subtractedAmount)
- Description: Decreases the allowance for a spender.
- Access: External.
- Reverts: If the new allowance underflows (i.e., `subtractedAmount` > current allowance).
- State Changes: Subtracts `subtractedAmount` from `allowance[msg.sender][spender]`.
- Events: Emits `Approval(msg.sender, spender, newAmount)`.
- Returns: True.

permit(owner, spender, amount, deadline, v, r, s)
- Description: Sets an allowance using an EIP-2612 signature.
- Access: External.
- Reverts:
  - If `deadline` is less than the current block timestamp.
  - If the recovered signer from the signature is not the `owner` or is the zero address.
- State Changes:
  - Increments `nonces[owner]`.
  - Sets `allowance[owner][spender]` to `amount`.
- Events: Emits `Approval(owner, spender, amount)`.

incrementDistroStage(newStage)
- Description: Advances the distribution stage. Only callable by the developer treasury.
- Access: External.
- Reverts:
  - If `msg.sender` is not `DEV_KASASI`.
  - If `newStage` is not exactly `distroStage + 1`.
  - If `totalMinted` is not equal to `supplyCap()` (ensuring all tokens for the current stage have been minted).
  - If `newStage` is `FinalUnlock` and the current block timestamp is not greater than 1832306400 (Year 2028).
- State Changes:
  - Sets `distroStage` to `newStage`.
  - If `newStage` is `DAOSaleStart` or `DAOAMMStart`: Mints 20,000,000 * 10^6 fully unlocked tokens to `DAO_KASASI`. Increases `totalMinted` and `totalSupply` by this amount.
- Events:
  - If auto-minting occurs: Emits `Transfer(address(this), DAO_KASASI, amount)`.
- External Calls: Calls `distroStageUpdated(newStage)` on the `DAO_KASASI` contract.

mint(amountAccount)
- Description: Mints tokens to an account. The `amountAccount` parameter packs the amount (upper 96 bits) and the recipient address (lower 160 bits).
- Access: Public.
- Reverts:
  - If `msg.sender` is not `DEV_KASASI` AND not (`distroStage` is `Presale2` AND `msg.sender` is `presale2Contract`).
  - If `totalMinted + amount` exceeds `supplyCap()`.
  - If the recipient address is `TCKOK`.
  - If the recipient address is `DAO_KASASI`.
- State Changes:
  - Calculates `unlocked` as `(amount + 3) / 4` (ceiling division by 4).
  - Calculates `locked` as `amount - unlocked`.
  - Increases `totalMinted` and `totalSupply` by `amount`.
  - Increases the recipient's balance by `unlocked`.
  - Increases `TCKOK`'s balance by `locked`.
- Events:
  - Emits `Transfer(address(this), account, unlocked)`.
  - Emits `Transfer(address(this), TCKOK, locked)`.
- External Calls: Calls `mint(account, locked, distroStage)` on the `KilitliTCKO` contract.

mintBulk(amountAccount)
- Description: Mints tokens to up to 10 accounts in a single transaction.
- Access: External.
- Reverts:
  - If `msg.sender` is not `DEV_KASASI`.
  - Any revert from the internal `mint` calls for non-zero entries.
- State Changes: Calls `mint` for each non-zero entry in the array.

setPresale2Contract(addr)
- Description: Sets the address of the presale2 contract.
- Access: External.
- Reverts: If `msg.sender` is not `DEV_KASASI`.
- State Changes: Sets `presale2Contract` to `addr`.

rescueToken(token)
- Description: Transfers all balance of a specified ERC20 token from this contract to the DAO Treasury.
- Access: External.
- Reverts: If `msg.sender` is not `DEV_KASASI`.
- State Changes: None directly on TCKO state, but triggers an external transfer.
- External Calls: Calls `transfer(DAO_KASASI, token.balanceOf(address(this)))` on the specified ERC20 token.

snapshot0BalanceOf(account)
- Description: Returns the balance of `account` at the time of the last snapshot0, or the current balance if no snapshot0 has been taken for this account.
- Access: External, view.
- Returns: The lower 48 bits of the stored balance if the tick marker matches, otherwise the current balance.

snapshot1BalanceOf(account)
- Description: Returns the balance of `account` at the time of the last snapshot1, or the current balance if no snapshot1 has been taken for this account.
- Access: External, view.
- Returns: The lower 48 bits of the stored balance if the tick marker matches, otherwise the current balance.

snapshot2BalanceOf(account)
- Description: Returns the balance of `account` at the time of the last snapshot2, or the current balance if no snapshot2 has been taken for this account.
- Access: External, view.
- Returns: The lower 48 bits of the stored balance if the tick marker matches, otherwise the current balance.

snapshot0()
- Description: Triggers a snapshot for the first voting slot.
- Access: External.
- Reverts: If `msg.sender` is not `OYLAMA` (the voting contract).
- State Changes: Increments the global `tick` variable by `1 << 232`.

snapshot1()
- Description: Triggers a snapshot for the second voting slot.
- Access: External.
- Reverts: If `msg.sender` is not `OYLAMA`.
- State Changes: If the current tick's second slot is at max value, it resets it to 0; otherwise, it increments the second slot by `1 << 212`.

snapshot2()
- Description: Triggers a snapshot for the third voting slot.
- Access: External.
- Reverts: If `msg.sender` is not `OYLAMA`.
- State Changes: If the current tick's third slot is at max value, it resets it to 0; otherwise, it increments the third slot by `1 << 192`.

4. Math Details
- Decimals: The token uses 6 decimal places.
- Supply Cap: The maximum supply is 100,000,000 * 10^6.
- Minting Ratio: When minting to external parties (not `DAO_KASASI`), the unlocked portion is calculated as the ceiling of `amount / 4` (i.e., `(amount + 3) / 4`). The remaining amount is locked.
- Redemption: When transferring to `DAO_KASASI`, the amount is burned from `totalSupply`. The redemption value is determined by the external `IDAOKasasi` contract based on the ratio of the redeemed amount to the total supply at that moment.
- Overflow/Underflow: The contract relies on Solidity 0.8.x checked arithmetic for standard operations. Unchecked blocks are used for bit-manipulation and snapshot logic where overflow is mathematically impossible due to the specific bit-width constraints (48 bits for balances, 20-24 bits for ticks).

5. Interactions with Other Contracts
- `KilitliTCKO` (TCKOK):
  - The TCKO contract holds the locked portion of minted tokens in the `TCKOK` contract.
  - `mint` calls `KilitliTCKO.mint(account, locked, distroStage)` to lock tokens.
  - `circulatingSupply` reads the balance of `TCKOK` to subtract locked tokens from the total supply.
  - Transfers to `TCKOK` are explicitly disallowed to maintain invariants.
- `IDAOKasasi` (DAO_KASASI):
  - `transfer` and `transferFrom` call `IDAOKasasi.redeem(payable(msg.sender/from), amount, totalSupply)` when the recipient is `DAO_KASASI`. This burns the TCKOs and distributes treasury assets.
  - `incrementDistroStage` calls `IDAOKasasi.distroStageUpdated(newStage)` to notify the treasury of the stage change.
  - `rescueToken` transfers accidental ERC20 balances to `DAO_KASASI`.
- `OYLAMA` (Voting Contract):
  - Only `OYLAMA` can call `snapshot0`, `snapshot1`, and `snapshot2` to trigger balance snapshots for voting.
- `presale2Contract`:
  - During the `Presale2` stage, this specific address is authorized to call `mint`.