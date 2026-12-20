1. Purpose of the Contract
The CentrifugeConnector contract acts as a bridge between the Centrifuge protocol and a tokenization system, managing the lifecycle of pools and their associated tranches. It is responsible for creating restricted tokens and memberlists for each tranche, updating tranche prices, and managing membership status. The contract ensures that only an authorized router can initiate these actions, maintaining strict control over the issuance and state of the financial instruments.

2. State Storage
The contract maintains the following state:
- A mapping of pool IDs (uint64) to Pool structs, where each Pool struct contains the pool ID and the timestamp of its creation.
- A nested mapping of pool IDs (uint64) to tranche IDs (bytes16) to Tranche structs. Each Tranche struct stores the address of the associated restricted token, the latest price of the tranche (stored in ray units, i.e., 10^27 precision), and the timestamp of the last price update.
- A mapping of addresses to uint256 values representing authorization status (wards), where a value of 1 indicates the address is authorized to perform administrative functions.
- An immutable address for the RestrictedTokenFactory, used to create new restricted tokens.
- An immutable address for the MemberlistFactory, used to create new memberlists.
- A mutable address for the Router, which is the only entity allowed to call the core operational functions.

3. Functions and Constructor

Constructor
- **Action**: Initializes the contract by setting the tokenFactory and memberlistFactory addresses to the provided arguments. It grants authorization (wards) to the deployer (msg.sender) and emits a Rely event.
- **Caller**: The deployer.
- **Reverts**: None.
- **State Changes**: Sets tokenFactory and memberlistFactory. Sets wards[msg.sender] to 1.
- **Events**: Emits Rely(msg.sender).
- **Returns**: None.

rely(address usr)
- **Action**: Grants administrative authorization to the specified user.
- **Caller**: Any authorized user (wards[msg.sender] == 1).
- **Reverts**: Reverts with "CentrifugeConnector/not-authorized" if the caller is not authorized.
- **State Changes**: Sets wards[usr] to 1.
- **Events**: Emits Rely(usr).
- **Returns**: None.

deny(address usr)
- **Action**: Revokes administrative authorization from the specified user.
- **Caller**: Any authorized user (wards[msg.sender] == 1).
- **Reverts**: Reverts with "CentrifugeConnector/not-authorized" if the caller is not authorized.
- **State Changes**: Sets wards[usr] to 0.
- **Events**: Emits Deny(usr).
- **Returns**: None.

file(bytes32 what, address data)
- **Action**: Updates the router address if the parameter "what" is "router".
- **Caller**: Any authorized user (wards[msg.sender] == 1).
- **Reverts**: 
  - Reverts with "CentrifugeConnector/not-authorized" if the caller is not authorized.
  - Reverts with "CentrifugeConnector/file-unrecognized-param" if "what" is not "router".
- **State Changes**: If "what" is "router", sets the router address to data.
- **Events**: Emits File(what, data).
- **Returns**: None.

addPool(uint64 poolId)
- **Action**: Registers a new pool with the given ID, recording the current block timestamp as the creation time.
- **Caller**: Only the router (msg.sender == address(router)).
- **Reverts**: Reverts with "CentrifugeConnector/not-the-router" if the caller is not the router.
- **State Changes**: Sets pools[poolId].poolId to poolId and pools[poolId].createdAt to block.timestamp.
- **Events**: Emits PoolAdded(poolId).
- **Returns**: None.

addTranche(uint64 poolId, bytes16 trancheId, string memory tokenName, string memory tokenSymbol)
- **Action**: Creates a new tranche within an existing pool. It initializes the tranche's price to 1 ray (10^27), creates a new restricted token via the token factory, creates a new memberlist via the memberlist factory, and links the memberlist to the token.
- **Caller**: Only the router (msg.sender == address(router)).
- **Reverts**: 
  - Reverts with "CentrifugeConnector/not-the-router" if the caller is not the router.
  - Reverts with "CentrifugeConnector/invalid-pool" if the pool does not exist (pools[poolId].createdAt is 0).
- **State Changes**: 
  - Sets tranches[poolId][trancheId].latestPrice to 10^27.
  - Sets tranches[poolId][trancheId].token to the address of the newly created restricted token.
- **Events**: Emits TrancheAdded(poolId, trancheId, token).
- **Returns**: None.

updateTokenPrice(uint64 poolId, bytes16 trancheId, uint256 price)
- **Action**: Updates the latest price of a specific tranche and records the timestamp of the update.
- **Caller**: Only the router (msg.sender == address(router)).
- **Reverts**: 
  - Reverts with "CentrifugeConnector/not-the-router" if the caller is not the router.
  - Reverts with "CentrifugeConnector/invalid-pool-or-tranche" if the tranche does not exist (tranches[poolId][trancheId].latestPrice is 0).
- **State Changes**: Sets tranches[poolId][trancheId].latestPrice to price and tranches[poolId][trancheId].lastPriceUpdate to block.timestamp.
- **Events**: None.
- **Returns**: None.

updateMember(uint64 poolId, bytes16 trancheId, address user, uint256 validUntil)
- **Action**: Updates the membership status of a user for a specific tranche by calling the associated memberlist contract.
- **Caller**: Only the router (msg.sender == address(router)).
- **Reverts**: 
  - Reverts with "CentrifugeConnector/not-the-router" if the caller is not the router.
  - Reverts with "CentrifugeConnector/invalid-pool-or-tranche" if the tranche does not exist (tranches[poolId][trancheId].latestPrice is 0).
- **State Changes**: No direct state changes in this contract; state changes occur in the external Memberlist contract.
- **Events**: None.
- **Returns**: None.

transferTo(uint64 poolId, bytes16 trancheId, address user, uint256 amount)
- **Action**: Mints a specified amount of the tranche's restricted token to a user, provided the user is a valid member.
- **Caller**: Only the router (msg.sender == address(router)).
- **Reverts**: 
  - Reverts with "CentrifugeConnector/not-the-router" if the caller is not the router.
  - Reverts with "CentrifugeConnector/not-a-member" if the user is not a member of the tranche's memberlist.
- **State Changes**: No direct state changes in this contract; state changes occur in the external RestrictedToken contract (minting tokens).
- **Events**: None.
- **Returns**: None.

4. Math Details
- **Price Precision**: Prices are stored in "ray" units, which implies a precision of 10^27. The initial price for a new tranche is set to 1 ray (10^27), representing a value of 1.0 in this precision.
- **Rounding**: No explicit rounding logic is present in this contract. Rounding behavior depends on the external contracts (RestrictedToken, Memberlist) if they perform calculations.
- **Overflow**: The contract relies on Solidity 0.7.6 behavior, which does not have built-in overflow checks for arithmetic operations. However, the primary operations are assignments and external calls, so overflow risk is minimal within this contract itself.
- **Fees**: No fees are calculated or deducted within this contract.
- **Decimals**: The token decimals are determined by the RestrictedTokenFactory and the specific RestrictedToken implementation, not by this contract.

5. Interactions with Other Contracts
- **RestrictedTokenFactory**: The contract calls newRestrictedToken(tokenName, tokenSymbol) to create a new restricted token for each tranche. The address of the created token is stored in the Tranche struct.
- **MemberlistFactory**: The contract calls newMemberlist() to create a new memberlist for each tranche. The address of the created memberlist is passed to the RestrictedToken.
- **RestrictedToken**: The contract calls depend("memberlist", memberlist) on the newly created token to link it with the memberlist. It also calls hasMember(user) to check membership before minting, and mint(user, amount) to issue tokens.
- **Memberlist**: The contract calls updateMember(user, validUntil) on the memberlist associated with a tranche to update a user's membership status.
- **Router**: The contract does not call the router; rather, it restricts its operational functions to be called only by the router. The router address is configurable via the file function.