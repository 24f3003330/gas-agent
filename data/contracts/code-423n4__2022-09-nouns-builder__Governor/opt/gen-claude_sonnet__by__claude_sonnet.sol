// SPDX-License-Identifier: MIT
pragma solidity 0.8.15;

import { UUPS } from "../../lib/proxy/UUPS.sol";
import { Ownable } from "../../lib/utils/Ownable.sol";
import { EIP712 } from "../../lib/utils/EIP712.sol";
import { SafeCast } from "../../lib/utils/SafeCast.sol";
import { GovernorStorageV1 } from "./storage/GovernorStorageV1.sol";
import { Token } from "../../token/Token.sol";
import { Treasury } from "../treasury/Treasury.sol";
import { IManager } from "../../manager/IManager.sol";
import { IGovernor } from "./IGovernor.sol";

/// @title Governor
/// @notice Proposal manager and transaction scheduler for a DAO
contract Governor is IGovernor, UUPS, Ownable, EIP712, GovernorStorageV1 {
    ///                                                          ///
    ///                         CONSTANTS                        ///
    ///                                                          ///

    /// @notice The EIP-712 typehash to vote with a signature
    bytes32 public constant VOTE_TYPEHASH = keccak256("Vote(address voter,uint256 proposalId,uint256 support,uint256 nonce,uint256 deadline)");

    /// @dev The number of basis points representing 100%
    uint256 private constant BPS_DENOMINATOR = 10_000;

    ///                                                          ///
    ///                         IMMUTABLES                       ///
    ///                                                          ///

    /// @dev The contract upgrade manager
    IManager private immutable manager;

    ///                                                          ///
    ///                         CONSTRUCTOR                      ///
    ///                                                          ///

    /// @param _manager The contract upgrade manager address
    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

    ///                                                          ///
    ///                         INITIALIZER                      ///
    ///                                                          ///

    /// @notice Initializes a DAO's governor
    /// @param _treasury The treasury address
    /// @param _token The governance token address
    /// @param _vetoer The address authorized to veto proposals
    /// @param _votingDelay The delay before voting starts, in seconds
    /// @param _votingPeriod The duration of voting, in seconds
    /// @param _proposalThresholdBps The proposal threshold in basis points
    /// @param _quorumThresholdBps The quorum threshold in basis points
    function initialize(
        address _treasury,
        address _token,
        address _vetoer,
        uint256 _votingDelay,
        uint256 _votingPeriod,
        uint256 _proposalThresholdBps,
        uint256 _quorumThresholdBps
    ) external initializer {
        if (msg.sender != address(manager)) revert ONLY_MANAGER();
        if (_treasury == address(0) || _token == address(0)) revert ADDRESS_ZERO();

        settings.treasury = Treasury(payable(_treasury));
        settings.token = Token(_token);
        settings.vetoer = _vetoer;
        settings.votingDelay = SafeCast.toUint48(_votingDelay);
        settings.votingPeriod = SafeCast.toUint48(_votingPeriod);
        settings.proposalThresholdBps = SafeCast.toUint16(_proposalThresholdBps);
        settings.quorumThresholdBps = SafeCast.toUint16(_quorumThresholdBps);

        __EIP712_init(string(abi.encodePacked(Token(_token).symbol(), " GOV")), "1");
        __Ownable_init(_treasury);
    }

    ///                                                          ///
    ///                        CREATE PROPOSAL                   ///
    ///                                                          ///

    /// @notice Hashes a proposal's details into a proposal id
    /// @param _targets The target addresses to call
    /// @param _values The ETH values of each call
    /// @param _calldatas The calldata of each call
    /// @param _descriptionHash The hash of the description
    function hashProposal(
        address[] memory _targets,
        uint256[] memory _values,
        bytes[] memory _calldatas,
        bytes32 _descriptionHash
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(_targets, _values, _calldatas, _descriptionHash));
    }

    /// @notice Creates a proposal
    /// @param _targets The target addresses to call
    /// @param _values The ETH values of each call
    /// @param _calldatas The calldata of each call
    /// @param _description The proposal description
    function propose(
        address[] memory _targets,
        uint256[] memory _values,
        bytes[] memory _calldatas,
        string memory _description
    ) external returns (bytes32) {
        uint256 currentThreshold = proposalThreshold();

        unchecked {
            if (getVotes(msg.sender, block.timestamp - 1) < currentThreshold) revert BELOW_PROPOSAL_THRESHOLD();
        }

        uint256 numTargets = _targets.length;

        if (numTargets == 0) revert PROPOSAL_TARGET_MISSING();
        if (numTargets != _values.length || numTargets != _calldatas.length) revert PROPOSAL_LENGTH_MISMATCH();

        bytes32 descriptionHash = keccak256(bytes(_description));
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, descriptionHash);

        Proposal memory proposal = _storeProposal(proposalId, currentThreshold);

        emit ProposalCreated(proposalId, _targets, _values, _calldatas, _description, descriptionHash, proposal);

        return proposalId;
    }

    /// @dev Stores a new proposal
    function _storeProposal(bytes32 _proposalId, uint256 _threshold) private returns (Proposal memory) {
        Proposal storage proposal = proposals[_proposalId];

        if (proposal.voteStart != 0) revert PROPOSAL_EXISTS(_proposalId);

        uint256 snapshot;
        uint256 deadline;

        unchecked {
            snapshot = block.timestamp + settings.votingDelay;
            deadline = snapshot + settings.votingPeriod;
        }

        proposal.voteStart = uint32(snapshot);
        proposal.voteEnd = uint32(deadline);
        proposal.proposalThreshold = uint32(_threshold);
        proposal.quorumVotes = uint32(quorum());
        proposal.proposer = msg.sender;
        proposal.timeCreated = uint32(block.timestamp);

        return proposal;
    }

    ///                                                          ///
    ///                          CAST VOTE                       ///
    ///                                                          ///

    /// @notice Casts a vote
    /// @param _proposalId The proposal id
    /// @param _support The support value (0 = Against, 1 = For, 2 = Abstain)
    function castVote(bytes32 _proposalId, uint256 _support) external returns (uint256) {
        return _castVote(_proposalId, msg.sender, _support, "");
    }

    /// @notice Casts a vote with a reason
    /// @param _proposalId The proposal id
    /// @param _support The support value (0 = Against, 1 = For, 2 = Abstain)
    /// @param _reason The vote reason
    function castVoteWithReason(
        bytes32 _proposalId,
        uint256 _support,
        string memory _reason
    ) external returns (uint256) {
        return _castVote(_proposalId, msg.sender, _support, _reason);
    }

    /// @notice Casts a signed vote
    /// @param _voter The voter address
    /// @param _proposalId The proposal id
    /// @param _support The support value (0 = Against, 1 = For, 2 = Abstain)
    /// @param _deadline The signature deadline
    /// @param _v The signature v value
    /// @param _r The signature r value
    /// @param _s The signature s value
    function castVoteBySig(
        address _voter,
        bytes32 _proposalId,
        uint256 _support,
        uint256 _deadline,
        uint8 _v,
        bytes32 _r,
        bytes32 _s
    ) external returns (uint256) {
        if (block.timestamp > _deadline) revert EXPIRED_SIGNATURE();

        bytes32 digest;

        unchecked {
            bytes32 structHash = keccak256(abi.encode(VOTE_TYPEHASH, _voter, _proposalId, _support, nonces[_voter]++, _deadline));

            digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        }

        address signer = ecrecover(digest, _v, _r, _s);

        if (signer == address(0) || signer != _voter) revert INVALID_SIGNATURE();

        return _castVote(_proposalId, _voter, _support, "");
    }

    /// @dev Records a vote
    function _castVote(
        bytes32 _proposalId,
        address _voter,
        uint256 _support,
        string memory _reason
    ) private returns (uint256) {
        if (state(_proposalId) != ProposalState.Active) revert VOTING_NOT_STARTED();

        mapping(address => bool) storage voted = hasVoted[_proposalId];

        if (voted[_voter]) revert ALREADY_VOTED();
        if (_support > 2) revert INVALID_VOTE();

        voted[_voter] = true;

        Proposal storage proposal = proposals[_proposalId];

        uint256 weight = getVotes(_voter, proposal.timeCreated);

        if (_support == 0) {
            proposal.againstVotes += uint32(weight);
        } else if (_support == 1) {
            proposal.forVotes += uint32(weight);
        } else {
            proposal.abstainVotes += uint32(weight);
        }

        emit VoteCast(_voter, _proposalId, _support, weight, _reason);

        return weight;
    }

    ///                                                          ///
    ///                    PROPOSAL LIFECYCLE                    ///
    ///                                                          ///

    /// @notice Queues a successful proposal in the treasury
    /// @param _proposalId The proposal id
    function queue(bytes32 _proposalId) external returns (uint256 eta) {
        if (state(_proposalId) != ProposalState.Succeeded) revert PROPOSAL_UNSUCCESSFUL();

        eta = settings.treasury.queue(_proposalId);

        emit ProposalQueued(_proposalId, eta);
    }

    /// @notice Executes a queued proposal
    /// @param _targets The target addresses to call
    /// @param _values The ETH values of each call
    /// @param _calldatas The calldata of each call
    /// @param _descriptionHash The hash of the description
    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable returns (bytes32) {
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, _descriptionHash);

        if (state(proposalId) != ProposalState.Queued) revert PROPOSAL_NOT_QUEUED(proposalId);

        proposals[proposalId].executed = true;

        emit ProposalExecuted(proposalId);

        settings.treasury.execute{ value: msg.value }(_targets, _values, _calldatas, _descriptionHash);

        return proposalId;
    }

    /// @notice Cancels a proposal
    /// @param _proposalId The proposal id
    function cancel(bytes32 _proposalId) external {
        Proposal storage proposal = _getUnexecutedProposal(_proposalId);
        address proposer = proposal.proposer;

        unchecked {
            if (msg.sender != proposer && getVotes(proposer, block.timestamp - 1) > proposal.proposalThreshold) revert INVALID_CANCEL();
        }

        proposal.canceled = true;

        _cancelIfQueued(_proposalId);

        emit ProposalCanceled(_proposalId);
    }

    /// @notice Vetoes a proposal
    /// @param _proposalId The proposal id
    function veto(bytes32 _proposalId) external {
        if (msg.sender != settings.vetoer) revert ONLY_VETOER();

        _getUnexecutedProposal(_proposalId).vetoed = true;

        _cancelIfQueued(_proposalId);

        emit ProposalVetoed(_proposalId);
    }

    /// @dev Returns a proposal, reverting if it does not exist or has been executed
    function _getUnexecutedProposal(bytes32 _proposalId) private view returns (Proposal storage proposal) {
        proposal = proposals[_proposalId];

        if (proposal.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        if (proposal.executed) revert PROPOSAL_ALREADY_EXECUTED();
    }

    /// @dev Removes a proposal from the treasury queue if present
    function _cancelIfQueued(bytes32 _proposalId) private {
        Treasury daoTreasury = settings.treasury;

        if (daoTreasury.isQueued(_proposalId)) daoTreasury.cancel(_proposalId);
    }

    ///                                                          ///
    ///                        PROPOSAL STATE                    ///
    ///                                                          ///

    /// @notice The state of a proposal
    /// @param _proposalId The proposal id
    function state(bytes32 _proposalId) public view returns (ProposalState) {
        Proposal storage proposal = proposals[_proposalId];

        uint256 voteStart = proposal.voteStart;

        if (voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();

        if (proposal.executed) return ProposalState.Executed;
        if (proposal.canceled) return ProposalState.Canceled;
        if (proposal.vetoed) return ProposalState.Vetoed;
        if (block.timestamp < voteStart) return ProposalState.Pending;
        if (block.timestamp < proposal.voteEnd) return ProposalState.Active;

        uint256 forVotes = proposal.forVotes;

        if (forVotes < proposal.againstVotes || forVotes < proposal.quorumVotes) return ProposalState.Defeated;

        Treasury daoTreasury = settings.treasury;

        if (daoTreasury.timestamp(_proposalId) == 0) return ProposalState.Succeeded;
        if (daoTreasury.isExpired(_proposalId)) return ProposalState.Expired;

        return ProposalState.Queued;
    }

    /// @notice The voting power of an account at a given timestamp
    /// @param _account The account address
    /// @param _timestamp The timestamp
    function getVotes(address _account, uint256 _timestamp) public view returns (uint256) {
        return settings.token.getPastVotes(_account, _timestamp);
    }

    /// @notice The current number of votes required to submit a proposal
    function proposalThreshold() public view returns (uint256) {
        return _bpsOfSupply(settings.proposalThresholdBps);
    }

    /// @notice The current number of votes required for quorum
    function quorum() public view returns (uint256) {
        return _bpsOfSupply(settings.quorumThresholdBps);
    }

    /// @dev Computes a basis points share of the token supply, rounding down
    function _bpsOfSupply(uint256 _bps) private view returns (uint256) {
        return (settings.token.totalSupply() * _bps) / BPS_DENOMINATOR;
    }

    /// @notice The details of a proposal
    /// @param _proposalId The proposal id
    function getProposal(bytes32 _proposalId) external view returns (Proposal memory) {
        return proposals[_proposalId];
    }

    /// @notice The timestamp when voting starts
    /// @param _proposalId The proposal id
    function proposalSnapshot(bytes32 _proposalId) external view returns (uint256) {
        return proposals[_proposalId].voteStart;
    }

    /// @notice The timestamp when voting ends
    /// @param _proposalId The proposal id
    function proposalDeadline(bytes32 _proposalId) external view returns (uint256) {
        return proposals[_proposalId].voteEnd;
    }

    /// @notice The vote counts of a proposal (against, for, abstain)
    /// @param _proposalId The proposal id
    function proposalVotes(bytes32 _proposalId)
        external
        view
        returns (
            uint256,
            uint256,
            uint256
        )
    {
        Proposal storage proposal = proposals[_proposalId];

        return (proposal.againstVotes, proposal.forVotes, proposal.abstainVotes);
    }

    /// @notice The timestamp when a proposal can be executed
    /// @param _proposalId The proposal id
    function proposalEta(bytes32 _proposalId) external view returns (uint256) {
        return settings.treasury.timestamp(_proposalId);
    }

    ///                                                          ///
    ///                           SETTINGS                       ///
    ///                                                          ///

    /// @notice The proposal threshold in basis points
    function proposalThresholdBps() external view returns (uint256) {
        return settings.proposalThresholdBps;
    }

    /// @notice The quorum threshold in basis points
    function quorumThresholdBps() external view returns (uint256) {
        return settings.quorumThresholdBps;
    }

    /// @notice The voting delay in seconds
    function votingDelay() external view returns (uint256) {
        return settings.votingDelay;
    }

    /// @notice The voting period in seconds
    function votingPeriod() external view returns (uint256) {
        return settings.votingPeriod;
    }

    /// @notice The vetoer address
    function vetoer() external view returns (address) {
        return settings.vetoer;
    }

    /// @notice The governance token address
    function token() external view returns (address) {
        return address(settings.token);
    }

    /// @notice The treasury address
    function treasury() external view returns (address) {
        return address(settings.treasury);
    }

    ///                                                          ///
    ///                       UPDATE SETTINGS                    ///
    ///                                                          ///

    /// @notice Updates the voting delay
    /// @param _newVotingDelay The new voting delay
    function updateVotingDelay(uint256 _newVotingDelay) external onlyOwner {
        emit VotingDelayUpdated(settings.votingDelay, _newVotingDelay);

        settings.votingDelay = SafeCast.toUint48(_newVotingDelay);
    }

    /// @notice Updates the voting period
    /// @param _newVotingPeriod The new voting period
    function updateVotingPeriod(uint256 _newVotingPeriod) external onlyOwner {
        emit VotingPeriodUpdated(settings.votingPeriod, _newVotingPeriod);

        settings.votingPeriod = SafeCast.toUint48(_newVotingPeriod);
    }

    /// @notice Updates the proposal threshold
    /// @param _newProposalThresholdBps The new proposal threshold in basis points
    function updateProposalThresholdBps(uint256 _newProposalThresholdBps) external onlyOwner {
        emit ProposalThresholdBpsUpdated(settings.proposalThresholdBps, _newProposalThresholdBps);

        settings.proposalThresholdBps = SafeCast.toUint16(_newProposalThresholdBps);
    }

    /// @notice Updates the quorum threshold
    /// @param _newQuorumVotesBps The new quorum threshold in basis points
    function updateQuorumThresholdBps(uint256 _newQuorumVotesBps) external onlyOwner {
        emit QuorumVotesBpsUpdated(settings.quorumThresholdBps, _newQuorumVotesBps);

        settings.quorumThresholdBps = SafeCast.toUint16(_newQuorumVotesBps);
    }

    /// @notice Updates the vetoer
    /// @param _newVetoer The new vetoer address
    function updateVetoer(address _newVetoer) external onlyOwner {
        if (_newVetoer == address(0)) revert ADDRESS_ZERO();

        emit VetoerUpdated(settings.vetoer, _newVetoer);

        settings.vetoer = _newVetoer;
    }

    /// @notice Burns the vetoer
    function burnVetoer() external onlyOwner {
        emit VetoerUpdated(settings.vetoer, address(0));

        delete settings.vetoer;
    }

    ///                                                          ///
    ///                       CONTRACT UPGRADE                   ///
    ///                                                          ///

    /// @dev Authorizes an upgrade to a registered implementation
    /// @param _newImpl The new implementation address
    function _authorizeUpgrade(address _newImpl) internal view override onlyOwner {
        if (!manager.isRegisteredUpgrade(_getImplementation(), _newImpl)) revert INVALID_UPGRADE(_newImpl);
    }
}
