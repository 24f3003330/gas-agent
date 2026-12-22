1. Purpose of the Contract
This contract serves as a bridge to facilitate the registration of Proof of Humanity submissions from Layer 1 (Ethereum) to Layer 2 (StarkNet). It verifies that a user is registered on the L1 Proof of Humanity protocol and, if so, triggers a cross-chain message to register the corresponding identity on the L2 StarkNet registry. It ensures that L2 registrations are only initiated by verified L1 users and that the necessary L2 configuration parameters are set before any operations can occur.

2. State
The contract maintains the following state variables:
- A reference to the Proof of Humanity proxy contract on L1, used to verify user registration status.
- A reference to the StarkNet Messaging contract, used to send messages to L2.
- The address of the Proof of Humanity registry contract on L2, stored as a 256-bit unsigned integer.
- The function selector for the registration function on the L2 registry contract, stored as a 256-bit unsigned integer.
- Ownership information inherited from the Ownable contract, identifying the owner who can configure L2 parameters.

3. Functions and Constructor

Constructor
- Description: Initializes the contract with the addresses of the Proof of Humanity proxy contract and the StarkNet Messaging contract.
- Caller: The deployer of the contract.
- Revert Conditions: None.
- State Changes: Sets the internal references for the Proof of Humanity proxy and StarkNet Messaging contracts.
- Events Emitted: None.
- Return Values: None.
- Edge Cases: None.

configureL2Parameters
- Description: Configures the L2-specific parameters, including the L2 registry contract address and the registration function selector.
- Caller: Only the contract owner.
- Revert Conditions:
  - Reverts with the string "ProofOfHumanityStarkNetBridge: L2 parameters can be set only once" if the L2 parameters have already been set (i.e., if either the L2 registry contract address or the registration selector is non-zero).
- State Changes: Sets the L2 registry contract address and the registration selector to the provided values.
- Events Emitted: None.
- Return Values: None.
- Edge Cases: This function can only be called once. Subsequent calls will revert.

registerToL2
- Description: Registers the caller's submission on L2 if it is registered on L1. It constructs a payload containing the sender's address, the L2 recipient address, and the current timestamp, then sends a message to L2.
- Caller: Any address that is registered on the L1 Proof of Humanity protocol.
- Revert Conditions:
  - Reverts with the custom error `L2ParametersNotSet` if the L2 parameters (registry contract address or registration selector) have not been set.
  - Reverts with the custom error `NotRegistered` (with the argument `submissionID` set to the sender's address) if the sender is not registered on the L1 Proof of Humanity protocol.
- State Changes: No persistent state changes in this contract.
- Events Emitted:
  - `L2RegistrationTriggered` with arguments:
    - `_submissionID`: The sender's address (indexed).
    - `_l2RecipientAddress`: The L2 recipient address provided as an argument.
    - `_timestamp`: The current block timestamp.
- Return Values: None.
- Edge Cases:
  - The sender's address is converted to a 256-bit unsigned integer for inclusion in the payload.
  - The timestamp used is the current block timestamp at the time of the call.

4. Math Details
- Rounding Direction: Not applicable, as no rounding operations are performed.
- Overflow Expectations: The contract uses 256-bit unsigned integers for L2 addresses and selectors. The sender's address is cast to a 256-bit unsigned integer, which is safe as Ethereum addresses are 160 bits. No overflow is expected in normal operation.
- Fees: No fees are charged by this contract.
- Decimals: Not applicable, as no decimal-based calculations are performed.

5. Interactions with Other Contracts
- Proof of Humanity Proxy Contract: The contract calls the `isRegistered` function on the Proof of Humanity proxy contract to verify if the sender is registered on L1.
- StarkNet Messaging Contract: The contract calls the `sendMessageToL2` function on the StarkNet Messaging contract to send a message to the L2 registry contract. The message includes the L2 registry contract address, the registration function selector, and a payload containing the sender's address, the L2 recipient address, and the timestamp.