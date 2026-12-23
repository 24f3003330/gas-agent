1. Purpose of the Contract
The Treasury contract serves as a secure, time-locked execution engine for a DAO, allowing the designated governor to schedule and execute complex multi-step transactions after a mandatory waiting period. It acts as a central vault that can hold ETH and various token standards (ERC-721 and ERC-1155) while enforcing a delay between the queuing of a proposal and its execution to allow for community review or emergency cancellation. The contract is designed to be upgradeable via a specific manager contract, ensuring that only authorized, registered implementations can replace the current logic.

2. State Storage
The contract maintains the following state variables:
- **manager**: An immutable reference to the contract upgrade manager, which is used to verify the legitimacy of contract upgrades.
- **owner**: The address currently authorized to queue, execute, and cancel proposals (inherited from the Ownable module).
- **settings.delay**: A 128-bit unsigned integer representing the time delay (in seconds) that must elapse between queuing a proposal and its execution.
- **settings.gracePeriod**: A 128-bit unsigned integer representing the additional time window (in seconds) after the execution delay during which a queued proposal remains valid and can be executed.
- **timestamps**: A mapping from a proposal ID (bytes32) to a uint256 timestamp. A non-zero value indicates that the proposal is queued, and the value represents the earliest timestamp at which the proposal can be executed.

3. Functions and Constructor

**Constructor**
- **Action**: Initializes the immutable `manager` variable.
- **Caller**: The deployment address (typically the deployer or factory).
- **Parameters**: `_manager` (address) - The address of the contract upgrade manager.
- **Reverts**: None specific to this contract logic, though standard deployment errors may apply.
- **State Changes**: Sets `manager` to `_manager`.
- **Events**: None.
- **Returns**: None.

**initialize**
- **Action**: Initializes the treasury instance, setting the owner and initial delay.
- **Caller**: Must be the `manager` contract.
- **Parameters**:
  - `_governor` (address): The address to be granted ownership.
  - `_delay` (uint256): The initial time delay for proposal execution.
- **Reverts**:
  - `ONLY_MANAGER()`: If `msg.sender` is not the address of the `manager`.
  - `ADDRESS_ZERO()`: If `_governor` is the zero address.
- **State Changes**:
  - Sets the `owner` to `_governor`.
  - Sets `settings.delay` to `_delay` (cast to uint128).
  - Sets `settings.gracePeriod` to 2 weeks (1,209,600 seconds).
- **Events**: Emits `DelayUpdated` with arguments `(0, _delay)`.
- **Returns**: None.
- **Edge Cases**: This function can only be called once due to the `initializer` modifier.

**timestamp**
- **Action**: Retrieves the execution timestamp for a specific proposal.
- **Caller**: Anyone (view function).
- **Parameters**: `_proposalId` (bytes32) - The ID of the proposal.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` - The timestamp at which the proposal becomes ready for execution, or 0 if not queued.

**isExpired**
- **Action**: Checks if a queued proposal has passed its execution window.
- **Caller**: Anyone (view function).
- **Parameters**: `_proposalId` (bytes32) - The ID of the proposal.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bool` - True if the current block timestamp is greater than the proposal's execution timestamp plus the grace period.

**isQueued**
- **Action**: Checks if a proposal is currently in the queue.
- **Caller**: Anyone (view function).
- **Parameters**: `_proposalId` (bytes32) - The ID of the proposal.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bool` - True if the timestamp for the proposal ID is non-zero.

**isReady**
- **Action**: Checks if a proposal is queued and the current time has reached the execution timestamp.
- **Caller**: Anyone (view function).
- **Parameters**: `_proposalId` (bytes32) - The ID of the proposal.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bool` - True if the proposal is queued and the current block timestamp is greater than or equal to the stored execution timestamp.

**hashProposal**
- **Action**: Computes the unique identifier for a proposal based on its execution details.
- **Caller**: Anyone (pure function).
- **Parameters**:
  - `_targets` (address[]): Array of target contract addresses.
  - `_values` (uint256[]): Array of ETH values to send with each call.
  - `_calldatas` (bytes[]): Array of calldata for each call.
  - `_descriptionHash` (bytes32): Hash of the proposal description.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bytes32` - The keccak256 hash of the ABI-encoded parameters.

**queue**
- **Action**: Schedules a proposal for execution after the delay.
- **Caller**: Must be the `owner` (governor).
- **Parameters**: `_proposalId` (bytes32) - The ID of the proposal to queue.
- **Reverts**:
  - `PROPOSAL_ALREADY_QUEUED()`: If the proposal ID already has a non-zero timestamp.
- **State Changes**:
  - Sets `timestamps[_proposalId]` to the current block timestamp plus `settings.delay`.
- **Events**: Emits `TransactionScheduled` with arguments `(_proposalId, eta)`, where `eta` is the calculated execution timestamp.
- **Returns**: `uint256` - The timestamp at which the proposal becomes ready for execution.

**execute**
- **Action**: Executes a queued proposal by making external calls to the specified targets.
- **Caller**: Must be the `owner` (governor).
- **Parameters**:
  - `_targets` (address[]): Array of target contract addresses.
  - `_values` (uint256[]): Array of ETH values to send with each call.
  - `_calldatas` (bytes[]): Array of calldata for each call.
  - `_descriptionHash` (bytes32): Hash of the proposal description.
- **Reverts**:
  - `EXECUTION_NOT_READY(proposalId)`: If the computed proposal ID is not ready for execution (either not queued or the delay has not passed).
  - `EXECUTION_FAILED(i)`: If any of the external calls at index `i` fails.
- **State Changes**:
  - Deletes the entry for the proposal ID from `timestamps`.
  - Transfers ETH to the targets as specified in `_values`.
- **Events**: Emits `TransactionExecuted` with arguments `(proposalId, _targets, _values, _calldatas)`.
- **Returns**: None.
- **Edge Cases**: The function reverts entirely if any single call in the batch fails, ensuring atomicity of the proposal execution.

**cancel**
- **Action**: Removes a queued proposal from the queue.
- **Caller**: Must be the `owner` (governor).
- **Parameters**: `_proposalId` (bytes32) - The ID of the proposal to cancel.
- **Reverts**:
  - `PROPOSAL_NOT_QUEUED()`: If the proposal ID does not have a non-zero timestamp.
- **State Changes**:
  - Deletes the entry for the proposal ID from `timestamps`.
- **Events**: Emits `TransactionCanceled` with arguments `(_proposalId)`.
- **Returns**: None.

**delay**
- **Action**: Retrieves the current execution delay.
- **Caller**: Anyone (view function).
- **Parameters**: None.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` - The current value of `settings.delay`.

**gracePeriod**
- **Action**: Retrieves the current execution grace period.
- **Caller**: Anyone (view function).
- **Parameters**: None.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` - The current value of `settings.gracePeriod`.

**updateDelay**
- **Action**: Updates the execution delay.
- **Caller**: Must be the Treasury contract itself (typically called by the Governor via a proposal).
- **Parameters**: `_newDelay` (uint256) - The new delay value.
- **Reverts**:
  - `ONLY_TREASURY()`: If `msg.sender` is not the address of the Treasury contract.
- **State Changes**:
  - Sets `settings.delay` to `_newDelay` (cast to uint128).
- **Events**: Emits `DelayUpdated` with arguments `(oldDelay, _newDelay)`.
- **Returns**: None.

**updateGracePeriod**
- **Action**: Updates the execution grace period.
- **Caller**: Must be the Treasury contract itself (typically called by the Governor via a proposal).
- **Parameters**: `_newGracePeriod` (uint256) - The new grace period value.
- **Reverts**:
  - `ONLY_TREASURY()`: If `msg.sender` is not the address of the Treasury contract.
- **State Changes**:
  - Sets `settings.gracePeriod` to `_newGracePeriod` (cast to uint128).
- **Events**: Emits `GracePeriodUpdated` with arguments `(oldGracePeriod, _newGracePeriod)`.
- **Returns**: None.

**onERC721Received**
- **Action**: Accepts ERC-721 token transfers.
- **Caller**: Any ERC-721 token contract.
- **Parameters**: Standard ERC-721 receiver parameters.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bytes4` - The selector for `onERC721Received`.

**onERC1155Received**
- **Action**: Accepts single ERC-1155 token transfers.
- **Caller**: Any ERC-1155 token contract.
- **Parameters**: Standard ERC-1155 receiver parameters.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bytes4` - The selector for `onERC1155Received`.

**onERC1155BatchReceived**
- **Action**: Accepts batch ERC-1155 token transfers.
- **Caller**: Any ERC-1155 token contract.
- **Parameters**: Standard ERC-1155 batch receiver parameters.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bytes4` - The selector for `onERC1155BatchReceived`.

**receive**
- **Action**: Accepts raw ETH transfers.
- **Caller**: Anyone.
- **Parameters**: None.
- **Reverts**: None.
- **State Changes**: Increases the contract's ETH balance.
- **Events**: None.
- **Returns**: None.

**_authorizeUpgrade**
- **Action**: Validates that an upgrade is authorized and the new implementation is registered.
- **Caller**: The Treasury contract itself (called internally by the UUPS proxy logic).
- **Parameters**: `_newImpl` (address) - The address of the new implementation.
- **Reverts**:
  - `ONLY_TREASURY()`: If `msg.sender` is not the address of the Treasury contract.
  - `INVALID_UPGRADE(_newImpl)`: If the manager does not recognize the transition from the current implementation to `_newImpl` as a valid registered upgrade.
- **State Changes**: None.
- **Events**: None.
- **Returns**: None.

4. Math Details
- **Rounding**: No rounding is performed; all time calculations are in seconds using integer arithmetic.
- **Overflow**: The contract uses `unchecked` blocks for timestamp calculations (`block.timestamp + settings.delay`) and loop increments, assuming that the values will not realistically overflow uint256.
- **Fees**: No fees are charged by the Treasury contract.
- **Decimals**: No decimal handling is required as the contract deals with whole seconds and whole ETH units (wei).

5. Interactions with Other Contracts
- **IManager**: The Treasury interacts with the `IManager` contract to verify that it is the authorized caller during initialization and to validate that proposed upgrades are registered and legitimate.
- **Target Contracts**: During the `execute` function, the Treasury makes external calls to arbitrary target contracts specified in the proposal. It sends ETH and calldata to these targets and reverts the entire transaction if any call fails.
- **Token Contracts**: The Treasury implements the ERC-721 and ERC-1155 receiver interfaces, allowing it to receive tokens from any compliant token contract.