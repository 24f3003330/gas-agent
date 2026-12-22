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

contract Governor is IGovernor, UUPS, Ownable, EIP712, GovernorStorageV1 {
    bytes32 public constant VOTE_TYPEHASH = keccak256("Vote(address voter,uint256 proposalId,uint256 support,uint256 nonce,uint256 deadline)");

    uint256 private constant BPS_DENOMINATOR = 10_000;

    /// @dev Immutable manager used for upgrade authorization and initialization checks.
    IManager internal immutable manager;

    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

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

        settings.treasury = _treasury;
        settings.token = _token;
        settings.vetoer = _vetoer;
        settings.votingDelay = SafeCast.toUint48(_votingDelay);
        settings.votingPeriod = SafeCast.toUint48(_votingPeriod);
        settings.proposalThresholdBps = SafeCast.toUint16(_proposalThresholdBps);
        settings.quorumThresholdBps = SafeCast.toUint16(_quorumThresholdBps);

        string memory symbol = Token(_token).symbol();
        __EIP712_init(string.concat(symbol, " GOV"), "1");

        _transferOwnership(_treasury);
    }

    function hashProposal(
        address[] memory _targets,
        uint256[] memory _values,
        bytes[] memory _calldatas,
        bytes32 _descriptionHash
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(_targets, _values, _calldatas, _descriptionHash));
    }

    function propose(
        address[] memory _targets,
        uint256[] memory _values,
        bytes[] memory _calldatas,
        string memory _description
    ) external returns (bytes32) {
        uint256 threshold = proposalThreshold();
        uint256 previousTimestamp;
        unchecked {
            previousTimestamp = block.timestamp - 1;
        }
        if (getVotes(msg.sender, previousTimestamp) < threshold) revert BELOW_PROPOSAL_THRESHOLD();

        if (_targets.length == 0) revert PROPOSAL_TARGET_MISSING();
        if (_targets.length != _values.length || _targets.length != _calldatas.length) {
            revert PROPOSAL_LENGTH_MISMATCH();
        }

        bytes32 descriptionHash = keccak256(bytes(_description));
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, descriptionHash);

        if (proposals[proposalId].voteStart != 0) revert PROPOSAL_EXISTS(proposalId);

        uint256 snapshot;
        uint256 deadline;
        unchecked {
            snapshot = block.timestamp + settings.votingDelay;
            deadline = snapshot + settings.votingPeriod;
        }

        Proposal memory proposal = Proposal({
            voteStart: SafeCast.toUint32(snapshot),
            voteEnd: SafeCast.toUint32(deadline),
            proposalThreshold: SafeCast.toUint32(threshold),
            quorumVotes: SafeCast.toUint32(quorum()),
            proposer: msg.sender,
            timeCreated: SafeCast.toUint32(block.timestamp),
            forVotes: 0,
            againstVotes: 0,
            abstainVotes: 0,
            executed: false,
            canceled: false,
            vetoed: false
        });

        proposals[proposalId] = proposal;

        emit ProposalCreated(proposalId, _targets, _values, _calldatas, _description, descriptionHash, proposal);

        return proposalId;
    }

    function castVote(bytes32 _proposalId, uint256 _support) external returns (uint256) {
        return _castVote(msg.sender, _proposalId, _support, "");
    }

    function castVoteWithReason(
        bytes32 _proposalId,
        uint256 _support,
        string memory _reason
    ) external returns (uint256) {
        return _castVote(msg.sender, _proposalId, _support, _reason);
    }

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

        uint256 nonce = nonces[_voter];
        nonces[_voter] = nonce + 1;

        bytes32 structHash = keccak256(
            abi.encode(VOTE_TYPEHASH, _voter, uint256(_proposalId), _support, nonce, _deadline)
        );
        address signer = ecrecover(_hashTypedDataV4(structHash), _v, _r, _s);
        if (signer == address(0) || signer != _voter) revert INVALID_SIGNATURE();

        return _castVote(_voter, _proposalId, _support, "");
    }

    function queue(bytes32 _proposalId) external returns (uint256 eta) {
        if (state(_proposalId) != ProposalState.Succeeded) revert PROPOSAL_UNSUCCESSFUL();

        eta = Treasury(settings.treasury).queue(_proposalId);

        emit ProposalQueued(_proposalId, eta);
    }

    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable returns (bytes32) {
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, _descriptionHash);

        if (state(proposalId) != ProposalState.Queued) revert PROPOSAL_NOT_QUEUED(proposalId);

        proposals[proposalId].executed = true;

        Treasury(settings.treasury).execute{ value: msg.value }(proposalId, _targets, _values, _calldatas);

        emit ProposalExecuted(proposalId);

        return proposalId;
    }

    function cancel(bytes32 _proposalId) external {
        if (state(_proposalId) == ProposalState.Executed) revert PROPOSAL_ALREADY_EXECUTED();

        Proposal storage proposal = proposals[_proposalId];

        if (msg.sender != proposal.proposer) {
            uint256 previousTimestamp;
            unchecked {
                previousTimestamp = block.timestamp - 1;
            }
            if (getVotes(proposal.proposer, previousTimestamp) >= proposalThreshold()) {
                revert INVALID_CANCEL();
            }
        }

        proposal.canceled = true;

        if (Treasury(settings.treasury).isQueued(_proposalId)) {
            Treasury(settings.treasury).cancel(_proposalId);
        }

        emit ProposalCanceled(_proposalId);
    }

    function veto(bytes32 _proposalId) external {
        if (msg.sender != settings.vetoer) revert ONLY_VETOER();
        if (state(_proposalId) == ProposalState.Executed) revert PROPOSAL_ALREADY_EXECUTED();

        Proposal storage proposal = proposals[_proposalId];
        proposal.vetoed = true;

        if (Treasury(settings.treasury).isQueued(_proposalId)) {
            Treasury(settings.treasury).cancel(_proposalId);
        }

        emit ProposalVetoed(_proposalId);
    }

    function state(bytes32 _proposalId) public view returns (ProposalState) {
        Proposal storage proposal = proposals[_proposalId];

        if (proposal.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();

        if (proposal.executed) return ProposalState.Executed;
        if (proposal.canceled) return ProposalState.Canceled;
        if (proposal.vetoed) return ProposalState.Vetoed;
        if (block.timestamp < proposal.voteStart) return ProposalState.Pending;
        if (block.timestamp < proposal.voteEnd) return ProposalState.Active;

        if (proposal.forVotes < proposal.againstVotes || proposal.forVotes < proposal.quorumVotes) {
            return ProposalState.Defeated;
        }

        if (Treasury(settings.treasury).timestamp(_proposalId) == 0) return ProposalState.Succeeded;
        if (Treasury(settings.treasury).isExpired(_proposalId)) return ProposalState.Expired;

        return ProposalState.Queued;
    }

    function getVotes(address _account, uint256 _timestamp) public view returns (uint256) {
        return Token(settings.token).getPastVotes(_account, _timestamp);
    }

    function proposalThreshold() public view returns (uint256) {
        return (uint256(settings.proposalThresholdBps) * Token(settings.token).totalSupply()) / BPS_DENOMINATOR;
    }

    function quorum() public view returns (uint256) {
        return (uint256(settings.quorumThresholdBps) * Token(settings.token).totalSupply()) / BPS_DENOMINATOR;
    }

    function getProposal(bytes32 _proposalId) external view returns (Proposal memory) {
        return proposals[_proposalId];
    }

    function proposalSnapshot(bytes32 _proposalId) external view returns (uint256) {
        return proposals[_proposalId].voteStart;
    }

    function proposalDeadline(bytes32 _proposalId) external view returns (uint256) {
        return proposals[_proposalId].voteEnd;
    }

    function proposalVotes(bytes32 _proposalId) external view returns (uint256, uint256, uint256) {
        Proposal storage proposal = proposals[_proposalId];
        return (proposal.againstVotes, proposal.forVotes, proposal.abstainVotes);
    }

    function proposalEta(bytes32 _proposalId) external view returns (uint256) {
        return Treasury(settings.treasury).timestamp(_proposalId);
    }

    function proposalThresholdBps() external view returns (uint256) {
        return settings.proposalThresholdBps;
    }

    function quorumThresholdBps() external view returns (uint256) {
        return settings.quorumThresholdBps;
    }

    function votingDelay() external view returns (uint256) {
        return settings.votingDelay;
    }

    function votingPeriod() external view returns (uint256) {
        return settings.votingPeriod;
    }

    function vetoer() external view returns (address) {
        return settings.vetoer;
    }

    function token() external view returns (address) {
        return settings.token;
    }

    function treasury() external view returns (address) {
        return settings.treasury;
    }

    function updateVotingDelay(uint256 _newVotingDelay) external onlyOwner {
        uint256 oldDelay = settings.votingDelay;
        settings.votingDelay = SafeCast.toUint48(_newVotingDelay);
        emit VotingDelayUpdated(oldDelay, _newVotingDelay);
    }

    function updateVotingPeriod(uint256 _newVotingPeriod) external onlyOwner {
        uint256 oldPeriod = settings.votingPeriod;
        settings.votingPeriod = SafeCast.toUint48(_newVotingPeriod);
        emit VotingPeriodUpdated(oldPeriod, _newVotingPeriod);
    }

    function updateProposalThresholdBps(uint256 _newProposalThresholdBps) external onlyOwner {
        uint256 oldBps = settings.proposalThresholdBps;
        settings.proposalThresholdBps = SafeCast.toUint16(_newProposalThresholdBps);
        emit ProposalThresholdBpsUpdated(oldBps, _newProposalThresholdBps);
    }

    function updateQuorumThresholdBps(uint256 _newQuorumVotesBps) external onlyOwner {
        uint256 oldBps = settings.quorumThresholdBps;
        settings.quorumThresholdBps = SafeCast.toUint16(_newQuorumVotesBps);
        emit QuorumVotesBpsUpdated(oldBps, _newQuorumVotesBps);
    }

    function updateVetoer(address _newVetoer) external onlyOwner {
        if (_newVetoer == address(0)) revert ADDRESS_ZERO();
        address oldVetoer = settings.vetoer;
        settings.vetoer = _newVetoer;
        emit VetoerUpdated(oldVetoer, _newVetoer);
    }

    function burnVetoer() external onlyOwner {
        address oldVetoer = settings.vetoer;
        settings.vetoer = address(0);
        emit VetoerUpdated(oldVetoer, address(0));
    }

    function _authorizeUpgrade(address _newImpl) internal override onlyOwner {
        if (!manager.isRegisteredUpgrade(_newImpl)) revert INVALID_UPGRADE(_newImpl);
    }

    function _castVote(
        address _voter,
        bytes32 _proposalId,
        uint256 _support,
        string memory _reason
    ) internal returns (uint256 weight) {
        if (state(_proposalId) != ProposalState.Active) revert VOTING_NOT_STARTED();

        Proposal storage proposal = proposals[_proposalId];

        if (hasVoted[_proposalId][_voter]) revert ALREADY_VOTED();
        if (_support > 2) revert INVALID_VOTE();

        weight = getVotes(_voter, proposal.timeCreated);
        hasVoted[_proposalId][_voter] = true;

        if (_support == 0) {
            proposal.againstVotes += SafeCast.toUint32(weight);
        } else if (_support == 1) {
            proposal.forVotes += SafeCast.toUint32(weight);
        } else {
            proposal.abstainVotes += SafeCast.toUint32(weight);
        }

        emit VoteCast(_voter, _proposalId, _support, weight, _reason);
    }
}
