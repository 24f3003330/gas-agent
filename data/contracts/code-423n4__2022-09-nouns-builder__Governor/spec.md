1. Purpose of the Contract
The Governor contract serves as the proposal manager and transaction scheduler for a Decentralized Autonomous Organization (DAO). It allows token holders to submit proposals, vote on them using a governance token, and execute approved proposals through a designated Treasury contract. It also provides administrative controls for updating governance parameters and managing the contract's upgradeability.

2. State
The contract maintains the following state:
- **Settings**: A struct containing the Treasury address, the Governance Token address, the Vetoer address, the Voting Delay (in seconds), the Voting Period (in seconds), the Proposal Threshold Basis Points, and the Quorum Threshold Basis Points.
- **Proposals**: A mapping from Proposal ID (bytes32) to a Proposal struct. Each Proposal struct contains:
    - `voteStart`: The timestamp when voting begins (uint32).
    - `voteEnd`: The timestamp when voting ends (uint32).
    - `proposalThreshold`: The proposal threshold value at the time of creation (uint32).
    - `quorumVotes`: The quorum value at the time of creation (uint32).
    - `proposer`: The address that created the proposal.
    - `timeCreated`: The timestamp when the proposal was created (uint32).
    - `forVotes`: The total voting weight in favor (uint32).
    - `againstVotes`: The total voting weight against (uint32).
    - `abstainVotes`: The total voting weight abstaining (uint32).
    - `executed`: A boolean flag indicating if the proposal has been executed.
    - `canceled`: A boolean flag indicating if the proposal has been canceled.
    - `vetoed`: A boolean flag indicating if the proposal has been vetoed.
- **Has Voted**: A mapping from Proposal ID (bytes32) to a mapping from Voter Address to a boolean, indicating whether a specific voter has already voted on a specific proposal.
- **Nonces**: A mapping from Address to uint256, used for replay protection in signature-based voting.
- **Manager**: An immutable reference to the IManager contract used for upgrade authorization.
- **Owner**: The address of the current owner (managed via the Ownable inheritance), initially set to the Treasury address.

3. Functions

**Constructor**
- **Description**: Initializes the immutable `manager` variable.
- **Caller**: Any address (typically the deployer).
- **Reverts**: None.
- **State Changes**: Sets `manager` to the provided `_manager` address.
- **Events**: None.
- **Returns**: None.

**initialize**
- **Description**: Initializes the Governor contract with core settings. Can only be called once.
- **Caller**: Must be the `manager` address.
- **Reverts**:
    - `ONLY_MANAGER()` if `msg.sender` is not the manager.
    - `ADDRESS_ZERO()` if `_treasury` or `_token` is the zero address.
- **State Changes**:
    - Sets `settings.treasury` to `_treasury`.
    - Sets `settings.token` to `_token`.
    - Sets `settings.vetoer` to `_vetoer`.
    - Sets `settings.votingDelay` to `_votingDelay` (cast to uint48).
    - Sets `settings.votingPeriod` to `_votingPeriod` (cast to uint48).
    - Sets `settings.proposalThresholdBps` to `_proposalThresholdBps` (cast to uint16).
    - Sets `settings.quorumThresholdBps` to `_quorumThresholdBps` (cast to uint16).
    - Initializes EIP-712 domain with name `<TokenSymbol> GOV` and version "1".
    - Sets the contract owner to `_treasury`.
- **Events**: None.
- **Returns**: None.

**hashProposal**
- **Description**: Computes the unique identifier (hash) for a proposal based on its targets, values, calldatas, and description hash.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `bytes32` proposal ID.

**propose**
- **Description**: Creates a new proposal.
- **Caller**: Any address holding sufficient voting power.
- **Reverts**:
    - `BELOW_PROPOSAL_THRESHOLD()` if the caller's voting power at `block.timestamp - 1` is less than the current proposal threshold.
    - `PROPOSAL_TARGET_MISSING()` if the `_targets` array is empty.
    - `PROPOSAL_LENGTH_MISMATCH()` if the length of `_targets` does not match `_values` or `_calldatas`.
    - `PROPOSAL_EXISTS(proposalId)` if a proposal with the computed ID already exists (i.e., `voteStart` is not 0).
- **State Changes**:
    - Computes `snapshot` as `block.timestamp + settings.votingDelay`.
    - Computes `deadline` as `snapshot + settings.votingPeriod`.
    - Stores the proposal in `proposals[proposalId]` with:
        - `voteStart` = `snapshot` (cast to uint32).
        - `voteEnd` = `deadline` (cast to uint32).
        - `proposalThreshold` = current proposal threshold (cast to uint32).
        - `quorumVotes` = current quorum (cast to uint32).
        - `proposer` = `msg.sender`.
        - `timeCreated` = `block.timestamp` (cast to uint32).
- **Events**: `ProposalCreated(proposalId, _targets, _values, _calldatas, _description, descriptionHash, proposal)`.
- **Returns**: `bytes32` proposal ID.

**castVote**
- **Description**: Casts a vote on a proposal.
- **Caller**: Any address.
- **Reverts**:
    - `VOTING_NOT_STARTED()` if the proposal state is not `Active`.
    - `ALREADY_VOTED()` if the caller has already voted on this proposal.
    - `INVALID_VOTE()` if `_support` is greater than 2.
- **State Changes**:
    - Sets `hasVoted[_proposalId][msg.sender]` to true.
    - Increments the corresponding vote count (`forVotes`, `againstVotes`, or `abstainVotes`) by the voter's voting weight at the proposal's `timeCreated`.
- **Events**: `VoteCast(_voter, _proposalId, _support, weight, "")`.
- **Returns**: `uint256` voting weight used.

**castVoteWithReason**
- **Description**: Casts a vote on a proposal with a reason string.
- **Caller**: Any address.
- **Reverts**: Same as `castVote`.
- **State Changes**: Same as `castVote`.
- **Events**: `VoteCast(_voter, _proposalId, _support, weight, _reason)`.
- **Returns**: `uint256` voting weight used.

**castVoteBySig**
- **Description**: Casts a vote using an EIP-712 signature.
- **Caller**: Any address (relayer).
- **Reverts**:
    - `EXPIRED_SIGNATURE()` if `block.timestamp` is greater than `_deadline`.
    - `INVALID_SIGNATURE()` if the recovered signer is zero or does not match `_voter`.
    - `VOTING_NOT_STARTED()`, `ALREADY_VOTED()`, `INVALID_VOTE()` (inherited from internal `_castVote`).
- **State Changes**:
    - Increments `nonces[_voter]`.
    - Performs the same state changes as `castVote` for the `_voter`.
- **Events**: `VoteCast(_voter, _proposalId, _support, weight, "")`.
- **Returns**: `uint256` voting weight used.

**queue**
- **Description**: Queues a successful proposal for execution in the Treasury.
- **Caller**: Any address.
- **Reverts**:
    - `PROPOSAL_UNSUCCESSFUL()` if the proposal state is not `Succeeded`.
    - Reverts from `settings.treasury.queue` if the Treasury rejects the queueing.
- **State Changes**:
    - Calls `settings.treasury.queue(_proposalId)`.
- **Events**: `ProposalQueued(_proposalId, eta)`.
- **Returns**: `uint256` eta (execution timestamp).

**execute**
- **Description**: Executes a queued proposal.
- **Caller**: Any address.
- **Reverts**:
    - `PROPOSAL_NOT_QUEUED(proposalId)` if the proposal state is not `Queued`.
    - Reverts from `settings.treasury.execute` if the Treasury execution fails.
- **State Changes**:
    - Sets `proposals[proposalId].executed` to true.
    - Calls `settings.treasury.execute` with `msg.value`.
- **Events**: `ProposalExecuted(proposalId)`.
- **Returns**: `bytes32` proposal ID.

**cancel**
- **Description**: Cancels a proposal.
- **Caller**: The proposer, or any address if the proposer's voting power has dropped below the proposal threshold.
- **Reverts**:
    - `PROPOSAL_ALREADY_EXECUTED()` if the proposal state is `Executed`.
    - `INVALID_CANCEL()` if the caller is not the proposer and the proposer's current voting power is still above the proposal threshold.
    - Reverts from `settings.treasury.cancel` if the Treasury rejects the cancellation.
- **State Changes**:
    - Sets `proposals[_proposalId].canceled` to true.
    - If the proposal is currently queued in the Treasury, calls `settings.treasury.cancel(_proposalId)`.
- **Events**: `ProposalCanceled(_proposalId)`.
- **Returns**: None.

**veto**
- **Description**: Vetoes a proposal.
- **Caller**: Must be the `settings.vetoer`.
- **Reverts**:
    - `ONLY_VETOER()` if `msg.sender` is not the vetoer.
    - `PROPOSAL_ALREADY_EXECUTED()` if the proposal state is `Executed`.
    - Reverts from `settings.treasury.cancel` if the Treasury rejects the cancellation.
- **State Changes**:
    - Sets `proposals[_proposalId].vetoed` to true.
    - If the proposal is currently queued in the Treasury, calls `settings.treasury.cancel(_proposalId)`.
- **Events**: `ProposalVetoed(_proposalId)`.
- **Returns**: None.

**state**
- **Description**: Returns the current state of a proposal.
- **Caller**: Any address.
- **Reverts**:
    - `PROPOSAL_DOES_NOT_EXIST()` if the proposal's `voteStart` is 0.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `ProposalState` enum value. Logic:
    1. `Executed` if `executed` is true.
    2. `Canceled` if `canceled` is true.
    3. `Vetoed` if `vetoed` is true.
    4. `Pending` if `block.timestamp < voteStart`.
    5. `Active` if `block.timestamp < voteEnd`.
    6. `Defeated` if `forVotes < againstVotes` OR `forVotes < quorumVotes`.
    7. `Succeeded` if `settings.treasury.timestamp(_proposalId)` is 0 (not yet queued).
    8. `Expired` if `settings.treasury.isExpired(_proposalId)` is true.
    9. `Queued` otherwise.

**getVotes**
- **Description**: Returns the voting power of an account at a specific timestamp.
- **Caller**: Any address.
- **Reverts**: None (delegates to token).
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` voting power.

**proposalThreshold**
- **Description**: Returns the current minimum voting power required to propose.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` threshold.

**quorum**
- **Description**: Returns the current minimum voting power required for quorum.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` quorum.

**getProposal**
- **Description**: Returns the full proposal struct.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `Proposal` struct.

**proposalSnapshot**
- **Description**: Returns the timestamp when voting starts.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` timestamp.

**proposalDeadline**
- **Description**: Returns the timestamp when voting ends.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` timestamp.

**proposalVotes**
- **Description**: Returns the vote counts for a proposal.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` againstVotes, `uint256` forVotes, `uint256` abstainVotes.

**proposalEta**
- **Description**: Returns the execution timestamp from the Treasury.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` timestamp.

**proposalThresholdBps**
- **Description**: Returns the proposal threshold in basis points.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` basis points.

**quorumThresholdBps**
- **Description**: Returns the quorum threshold in basis points.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` basis points.

**votingDelay**
- **Description**: Returns the voting delay in seconds.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` seconds.

**votingPeriod**
- **Description**: Returns the voting period in seconds.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `uint256` seconds.

**vetoer**
- **Description**: Returns the vetoer address.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `address` vetoer.

**token**
- **Description**: Returns the governance token address.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `address` token.

**treasury**
- **Description**: Returns the treasury address.
- **Caller**: Any address.
- **Reverts**: None.
- **State Changes**: None.
- **Events**: None.
- **Returns**: `address` treasury.

**updateVotingDelay**
- **Description**: Updates the voting delay.
- **Caller**: Must be the Owner.
- **Reverts**: `OwnableUnauthorizedAccount` (from Ownable) if not owner.
- **State Changes**: Sets `settings.votingDelay` to `_newVotingDelay` (cast to uint48).
- **Events**: `VotingDelayUpdated(oldDelay, newDelay)`.
- **Returns**: None.

**updateVotingPeriod**
- **Description**: Updates the voting period.
- **Caller**: Must be the Owner.
- **Reverts**: `OwnableUnauthorizedAccount` (from Ownable) if not owner.
- **State Changes**: Sets `settings.votingPeriod` to `_newVotingPeriod` (cast to uint48).
- **Events**: `VotingPeriodUpdated(oldPeriod, newPeriod)`.
- **Returns**: None.

**updateProposalThresholdBps**
- **Description**: Updates the proposal threshold basis points.
- **Caller**: Must be the Owner.
- **Reverts**: `OwnableUnauthorizedAccount` (from Ownable) if not owner.
- **State Changes**: Sets `settings.proposalThresholdBps` to `_newProposalThresholdBps` (cast to uint16).
- **Events**: `ProposalThresholdBpsUpdated(oldBps, newBps)`.
- **Returns**: None.

**updateQuorumThresholdBps**
- **Description**: Updates the quorum threshold basis points.
- **Caller**: Must be the Owner.
- **Reverts**: `OwnableUnauthorizedAccount` (from Ownable) if not owner.
- **State Changes**: Sets `settings.quorumThresholdBps` to `_newQuorumVotesBps` (cast to uint16).
- **Events**: `QuorumVotesBpsUpdated(oldBps, newBps)`.
- **Returns**: None.

**updateVetoer**
- **Description**: Updates the vetoer address.
- **Caller**: Must be the Owner.
- **Reverts**:
    - `OwnableUnauthorizedAccount` (from Ownable) if not owner.
    - `ADDRESS_ZERO()` if `_newVetoer` is the zero address.
- **State Changes**: Sets `settings.vetoer` to `_newVetoer`.
- **Events**: `VetoerUpdated(oldVetoer, newVetoer)`.
- **Returns**: None.

**burnVetoer**
- **Description**: Removes the vetoer by setting it to the zero address.
- **Caller**: Must be the Owner.
- **Reverts**: `OwnableUnauthorizedAccount` (from Ownable) if not owner.
- **State Changes**: Sets `settings.vetoer` to the zero address.
- **Events**: `VetoerUpdated(oldVetoer, address(0))`.
- **Returns**: None.

**_authorizeUpgrade**
- **Description**: Internal function to authorize contract upgrades.
- **Caller**: Must be the Owner (via `onlyOwner` modifier).
- **Reverts**:
    - `OwnableUnauthorizedAccount` (from Ownable) if not owner.
    - `INVALID_UPGRADE(_newImpl)` if `manager.isRegisteredUpgrade` returns false.
- **State Changes**: None.
- **Events**: None.
- **Returns**: None.

4. Math Details
- **Rounding**: All division operations for thresholds and quorum use integer division, which truncates (rounds down).
- **Overflow/Underflow**: The contract relies on Solidity 0.8.x built-in overflow checks. However, specific calculations like `snapshot` and `deadline` are marked as `unchecked` because they are expected not to overflow in realistic scenarios (timestamps are far from uint256 max). Similarly, `getVotes` subtraction `block.timestamp - 1` is unchecked.
- **Fees**: No fees are charged by the Governor contract itself.
- **Decimals**: The contract does not handle decimals directly; it relies on the `Token` contract's `getPastVotes` to return the correct voting power. Basis points are used for thresholds (10,000 = 100%).

5. Interactions with Other Contracts
- **Token**: The Governor interacts with the `Token` contract (governance token) to:
    - Retrieve the symbol for EIP-712 initialization.
    - Retrieve `totalSupply` for calculating thresholds and quorum.
    - Retrieve `getPastVotes` for determining voting power at specific timestamps.
- **Treasury**: The Governor interacts with the `Treasury` contract to:
    - Queue proposals (`queue`).
    - Execute proposals (`execute`).
    - Check if a proposal is queued (`isQueued`).
    - Check the execution timestamp (`timestamp`).
    - Check if a proposal is expired (`isExpired`).
    - Cancel queued proposals (`cancel`).
- **Manager**: The Governor interacts with the `IManager` contract to:
    - Verify that the caller is the manager during initialization.
    - Verify that a new implementation is a registered upgrade during `_authorizeUpgrade`.