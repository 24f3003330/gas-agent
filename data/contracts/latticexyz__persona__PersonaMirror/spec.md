1. Purpose of the Contract
The `PersonaMirror` contract serves as a Layer 2 (L2) proxy for a Layer 1 (L1) persona management system, allowing users to "impersonate" specific persona identities when interacting with consumer contracts on L2. It maintains a permissioned access control layer where persona owners can authorize specific users or functions to act on their behalf, while also providing a mechanism for the L1 system to revoke permissions or change ownership across the bridge. The contract supports Gas Station Network (GSN) relaying to allow users to perform actions without paying gas directly.

2. State Storage
The contract stores the following data:
- **Contract Owner**: The address of the entity that can manage the contract's trusted forwarder and change the contract owner.
- **L1 Persona Address**: The immutable address of the corresponding persona contract on Layer 1.
- **L2 Cross-Domain Messenger**: The immutable address of the L2 messenger contract used to verify messages from Layer 1.
- **Persona Owners**: A mapping from a persona ID to the address of its current owner.
- **Persona Nonces**: A mapping from a persona ID to a nonce value. This nonce is incremented when the persona is "nuked" or its owner is changed via the bridge, effectively invalidating previous transient data.
- **Persona Transient Data**: A two-level mapping from persona ID to nonce, which then maps to a structure containing authorizations. This structure maps a user address to a consumer address, storing whether the user is authorized and a list of specific function signatures they are allowed to call.
- **Active Personas**: A two-level mapping from a user address to a consumer address, storing the currently active persona ID and the nonce of that persona at the time of activation. This allows the system to detect if a persona has been invalidated (via nonce increment) while a user is still trying to use it.

3. Functions and Constructor

**Constructor**
- **Inputs**: `personaL1Addr` (address), `ovmL2CrossDomainMessengerAddr` (address).
- **Behavior**: Initializes the `personaOwner` to the deployer (`msg.sender`). Sets the immutable `personaL1` and `ovmL2CrossDomainMessenger` addresses.
- **Reverts**: None.
- **Events**: None.

**versionRecipient**
- **Visibility**: Public, Pure.
- **Behavior**: Returns the string "0.0.1" to identify the GSN recipient version.
- **Reverts**: None.
- **Returns**: String "0.0.1".

**getActivePersona**
- **Visibility**: Public, View.
- **Inputs**: `user` (address), `consumer` (address).
- **Behavior**: Checks if the user has an active persona for the specified consumer. It compares the nonce stored in the user's active persona record against the current nonce of that persona ID. If they match, the persona is considered active; otherwise, it is considered expired.
- **Reverts**: None.
- **Returns**: The `personaId` if active, otherwise 0.

**isAuthorized**
- **Visibility**: Public, View.
- **Inputs**: `personaId` (uint256), `user` (address), `consumer` (address), `fnSignature` (bytes4).
- **Behavior**: Determines if a user is authorized to call a specific function on a consumer contract using a specific persona.
    1. If the `user` is the owner of the `personaId`, returns true.
    2. If the user has "Consumer Specific" permission (authorized for all functions on that consumer), returns true.
    3. If the user has "Function Specific" permission, it iterates through the list of authorized function signatures. If the provided `fnSignature` matches any in the list, returns true.
    4. Otherwise, returns false.
- **Reverts**: None.
- **Returns**: Boolean indicating authorization status.

**setTrustedForwarder**
- **Visibility**: Public.
- **Inputs**: `trustedForwarderAddr` (address).
- **Access Control**: Only callable by the `personaOwner` (contract owner).
- **Reverts**: Reverts with string "ONLY_CONTRACT_OWNER" if the caller is not the contract owner.
- **State Changes**: Updates the trusted forwarder address in the base GSN contract.
- **Events**: None.

**setOwner**
- **Visibility**: Public.
- **Inputs**: `newContractOwner` (address).
- **Access Control**: Only callable by the `personaOwner` (contract owner).
- **Reverts**:
    - Reverts with string "ONLY_CONTRACT_OWNER" if the caller is not the contract owner.
    - Reverts with string "ZERO_ADDR" if `newContractOwner` is the zero address.
- **State Changes**: Updates the `personaOwner` to the new address.
- **Events**: None.

**impersonate**
- **Visibility**: Public.
- **Inputs**: `personaId` (uint256), `consumer` (address).
- **Access Control**: The caller must be either the owner of the `personaId` or have non-DENY permission for the specified `consumer`.
- **Reverts**: Reverts with string "NOT_AUTHORIZED" if the caller is not the persona owner and does not have permission for the consumer.
- **State Changes**: Sets the `activePersona` for the caller and the consumer to the provided `personaId` and the current nonce of that persona.
- **Events**: Emits `Impersonate` with arguments `personaId`, `user` (caller), and `consumer`.

**deimpersonate**
- **Visibility**: Public.
- **Inputs**: `consumer` (address).
- **Access Control**: Any user can call this for themselves.
- **Reverts**: Reverts with string "NO_ACTIVE_PERSONA" if the caller does not have an active persona for the specified consumer (i.e., `getActivePersona` returns 0).
- **State Changes**: Deletes the `activePersona` entry for the caller and the consumer.
- **Events**: Emits `Deimpersonate` with arguments `personaId` (from the active record), `user` (caller), and `consumer`.

**authorize**
- **Visibility**: Public.
- **Inputs**: `personaId` (uint256), `user` (address), `consumer` (address), `fnSignatures` (bytes4[]).
- **Access Control**: Only callable by the owner of the `personaId`.
- **Reverts**: Reverts with string "ONLY_PERSONA_OWNER" if the caller is not the persona owner.
- **State Changes**: Sets the authorization for the `user` on the `consumer` to `isAuthorized = true` and stores the provided `fnSignatures`. If `fnSignatures` is empty, it grants consumer-specific permission. If not empty, it grants function-specific permission.
- **Events**: Emits `Authorize` with arguments `personaId`, `user`, `consumer`, and `fnSignatures`.

**deauthorize**
- **Visibility**: Public.
- **Inputs**: `personaId` (uint256), `user` (address), `consumer` (address).
- **Access Control**: Only callable by the owner of the `personaId`.
- **Reverts**: Reverts with string "ONLY_PERSONA_OWNER" if the caller is not the persona owner.
- **State Changes**:
    1. Deletes the authorization entry for the `user` on the `consumer` for this persona.
    2. Checks if the `user` currently has an active persona for this `consumer` that matches this `personaId`. If so, it deletes the active persona entry, effectively forcing the user to deimpersonate.
- **Events**: Emits `Deauthorize` with arguments `personaId`, `user`, and `consumer`.

**bridgeNuke**
- **Visibility**: Public.
- **Inputs**: `personaId` (uint256).
- **Access Control**: Only callable by the L1 Persona contract via the L2 Cross-Domain Messenger.
- **Reverts**: Reverts with string "ONLY_L1_PERSONA" if the message is not coming from the L2 Cross-Domain Messenger or if the original sender on L1 is not the `personaL1` address.
- **State Changes**: Increments the nonce for the `personaId` by 1. This invalidates all existing transient data (authorizations) and active personas for this persona ID.
- **Events**: Emits `BridgeNuke` with arguments `personaId` and the new `nonce`.

**bridgeChangeOwner**
- **Visibility**: Public.
- **Inputs**: `to` (address), `personaId` (uint256).
- **Access Control**: Only callable by the L1 Persona contract via the L2 Cross-Domain Messenger.
- **Reverts**: Reverts with string "ONLY_L1_PERSONA" if the message is not coming from the L2 Cross-Domain Messenger or if the original sender on L1 is not the `personaL1` address.
- **State Changes**:
    1. Records the current owner as `from`.
    2. Updates the `ownerOf` for `personaId` to `to`.
    3. Increments the nonce for the `personaId` by 1, invalidating previous transient data.
- **Events**: Emits `BridgeChangeOwner` with arguments `personaId`, `from`, `to`, and the new `nonce`.

4. Math Details
- **Nonce Incrementation**: The nonce is a `uint256` that is incremented by exactly 1 in `bridgeNuke` and `bridgeChangeOwner`. There is no overflow protection explicitly stated, but standard Solidity 0.8+ behavior will revert on overflow.
- **Permission Logic**:
    - **DENY**: Default state. No access.
    - **CONSUMER_SPECIFIC**: Triggered when `isAuthorized` is true and the list of `authorizedFns` is empty. Grants access to all functions on the consumer.
    - **FUNCTION_SPECIFIC**: Triggered when `isAuthorized` is true and the list of `authorizedFns` is not empty. Grants access only to the specific function signatures listed.
- **Active Persona Validation**: An active persona is considered valid only if the nonce stored in the `activePersona` mapping matches the current nonce in the `_nonce` mapping for that persona ID. This ensures that if a persona is nuked or its owner changed (incrementing the nonce), any previously active impersonations become invalid immediately.

5. Interactions with Other Contracts
- **BaseRelayRecipient**: The contract inherits from this GSN base contract, enabling it to accept relayed transactions. It overrides `versionRecipient` and uses `_msgSender()` to determine the actual caller in GSN contexts.
- **L2CrossDomainMessenger**: The contract interacts with this interface to verify that `bridgeNuke` and `bridgeChangeOwner` calls originate from the trusted L1 persona contract. It calls `xDomainMessageSender()` to retrieve the original sender address from the L1 side.
- **PersonaL1**: The address of the L1 contract is stored but not called directly by this contract. It is only used for verification in the `onlyL1Persona` modifier.