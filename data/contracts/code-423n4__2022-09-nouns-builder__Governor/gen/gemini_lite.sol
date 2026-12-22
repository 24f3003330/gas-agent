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
    using SafeCast for uint256;

    bytes32 public constant VOTE_TYPEHASH = keccak256("Vote(address voter,uint256 proposalId,uint256 support,uint256 nonce,uint256 deadline)");

    IManager public immutable manager;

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
        settings.votingDelay = _votingDelay.toUint48();
        settings.votingPeriod = _votingPeriod.toUint48();
        settings.proposalThresholdBps = _proposalThresholdBps.toUint16();
        settings.quorumThresholdBps = _quorumThresholdBps.toUint16();

        string memory tokenSymbol = Token(_token).symbol();
        string memory name = string(abi.encodePacked(tokenSymbol, " GOV"));
        _initializeEIP712(name, "1");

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
        if (_targets.length == 0) revert PROPOSAL_TARGET_MISSING();
        if (_targets.length != _values.length || _targets.length != _calldatas.length) {
            revert PROPOSAL_LENGTH_MISMATCH();
        }

        uint256 pastTimestamp;
        unchecked {
            pastTimestamp = block.timestamp - 1;
        }

        uint256 callerVotes = getVotes(msg.sender, pastTimestamp);
        uint256 currentThreshold = proposalThreshold();
        if (callerVotes < currentThreshold) revert BELOW_PROPOSAL_THRESHOLD();

        bytes32 descriptionHash = keccak256(bytes(_description));
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, descriptionHash);

        if (proposals[proposalId].voteStart != 0) revert PROPOSAL_EXISTS(proposalId);

        uint256 snapshot;
        uint256 deadline;
        unchecked {
            snapshot = block.timestamp + settings.votingDelay;
            deadline = snapshot + settings.votingPeriod;
        }

        Proposal memory prop = Proposal({
            voteStart: snapshot.toUint32(),
            voteEnd: deadline.toUint32(),
            proposalThreshold: currentThreshold.toUint32(),
            quorumVotes: quorum().toUint32(),
            proposer: msg.sender,
            timeCreated: block.timestamp.toUint32(),
            forVotes: 0,
            againstVotes: 0,
            abstainVotes: 0,
            executed: false,
            canceled: false,
            vetoed: false
        });

        proposals[proposalId] = prop;

        emit ProposalCreated(
            proposalId,
            _targets,
            _values,
            _calldatas,
            _description,
            descriptionHash,
            prop
        );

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

        bytes32 structHash = keccak256(
            abi.encode(VOTE_TYPEHASH, _voter, _proposalId, _support, nonces[_voter]++, _deadline)
        );
        bytes32 hash = _hashTypedDataV4(structHash);
        address signer = ecrecover(hash, _v, _r, _s);
        if (signer == address(0) || signer != _voter) revert INVALID_SIGNATURE();

        return _castVote(_voter, _proposalId, _support, "");
    }

    function _castVote(
        address _voter,
        bytes32 _proposalId,
        uint256 _support,
        string memory _reason
    ) internal returns (uint256) {
        Proposal storage proposal_ = proposals[_proposalId];
        if (proposal_.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        if (block.timestamp < proposal_.voteStart || block.timestamp > proposal_.voteEnd) {
            revert VOTING_NOT_STARTED();
        }
        if (hasVoted[_proposalId][_voter]) revert ALREADY_VOTED();
        if (_support > 2) revert INVALID_VOTE();

        hasVoted[_proposalId][_voter] = true;

        uint256 weight = getVotes(_voter, proposal_.timeCreated);

        if (_support == 0) {
            proposal_.againstVotes = (proposal_.againstVotes + weight).toUint32();
        } else if (_support == 1) {
            proposal_.forVotes = (proposal_.forVotes + weight).toUint32();
        } else if (_support == 2) {
            proposal_.abstainVotes = (proposal_.abstainVotes + weight).toUint32();
        }

        emit VoteCast(_voter, _proposalId, _support, weight, _reason);

        return weight;
    }

    function queue(bytes32 _proposalId) external returns (uint256 eta) {
        ProposalState currentStatus = state(_proposalId);
        if (currentStatus != ProposalState.Succeeded) revert PROPOSAL_UNSUCCESSFUL();

        eta = Treasury(settings.treasury).queue(_proposalId);
        emit ProposalQueued(_proposalId, eta);
        return eta;
    }

    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable returns (bytes32) {
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, _descriptionHash);
        ProposalState currentStatus = state(proposalId);
        if (currentStatus != ProposalState.Queued) revert PROPOSAL_NOT_QUEUED(proposalId);

        proposals[proposalId].executed = true;

        Treasury(settings.treasury).execute{ value: msg.value }(_targets, _values, _calldatas, _descriptionHash);

        emit ProposalExecuted(proposalId);
        return proposalId;
    }

    function cancel(bytes32 _proposalId) external {
        Proposal storage proposal_ = proposals[_proposalId];
        if (proposal_.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        if (proposal_.executed) revert PROPOSAL_ALREADY_EXECUTED();

        if (msg.sender != proposal_.proposer) {
            uint256 pastTimestamp;
            unchecked {
                pastTimestamp = block.timestamp - 1;
            }
            uint256 proposerVotes = getVotes(proposal_.proposer, pastTimestamp);
            if (proposerVotes >= proposal_.proposalThreshold) {
                revert INVALID_CANCEL();
            }
        }

        proposal_.canceled = true;

        if (Treasury(settings.treasury).isQueued(_proposalId)) {
            Treasury(settings.treasury).cancel(_proposalId);
        }

        emit ProposalCanceled(_proposalId);
    }

    function veto(bytes32 _proposalId) external {
        if (msg.sender != settings.vetoer) revert ONLY_VETOER();
        Proposal storage proposal_ = proposals[_proposalId];
        if (proposal_.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        if (proposal_.executed) revert PROPOSAL_ALREADY_EXECUTED();

        proposal_.vetoed = true;

        if (Treasury(settings.treasury).isQueued(_proposalId)) {
            Treasury(settings.treasury).cancel(_proposalId);
        }

        emit ProposalVetoed(_proposalId);
    }

    function state(bytes32 _proposalId) public view returns (ProposalState) {
        Proposal memory proposal_ = proposals[_proposalId];
        if (proposal_.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();

        if (proposal_.executed) return ProposalState.Executed;
        if (proposal_.canceled) return ProposalState.Canceled;
        if (proposal_.vetoed) return ProposalState.Vetoed;
        if (block.timestamp < proposal_.voteStart) return ProposalState.Pending;
        if (block.timestamp <= proposal_.voteEnd) return ProposalState.Active;
        if (proposal_.forVotes <= proposal_.againstVotes || proposal_.forVotes < proposal_.quorumVotes) {
            return ProposalState.Defeated;
        }

        Treasury treasuryContract = Treasury(settings.treasury);
        if (treasuryContract.timestamp(_proposalId) == 0) return ProposalState.Succeeded;
        if (treasuryContract.isExpired(_proposalId)) return ProposalState.Expired;

        return ProposalState.Queued;
    }

    function getVotes(address _account, uint256 _timestamp) public view returns (uint256) {
        return Token(settings.token).getPastVotes(_account, _timestamp);
    }

    function proposalThreshold() public view returns (uint256) {
        uint256 totalSupply = Token(settings.token).totalSupply();
        return (totalSupply * settings.proposalThresholdBps) / 10000;
    }

    function quorum() public view returns (uint256) {
        uint256 totalSupply = Token(settings.token).totalSupply();
        return (totalSupply * settings.quorumThresholdBps) / 10000;
    }

    function getProposal(bytes32 _proposalId) external view returns (Proposal memory) {
        if (proposals[_proposalId].voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        return proposals[_proposalId];
    }

    function proposalSnapshot(bytes32 _proposalId) external view returns (uint256) {
        if (proposals[_proposalId].voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        return proposals[_proposalId].voteStart;
    }

    function proposalDeadline(bytes32 _proposalId) external view returns (uint256) {
        if (proposals[_proposalId].voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        return proposals[_proposalId].voteEnd;
    }

    function proposalVotes(bytes32 _proposalId) external view returns (uint256, uint256, uint256) {
        if (proposals[_proposalId].voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
        Proposal memory p = proposals[_proposalId];
        return (p.againstVotes, p.forVotes, p.abstainVotes);
    }

    function proposalEta(bytes32 _proposalId) external view returns (uint256) {
        if (proposals[_proposalId].voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();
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
        settings.votingDelay = _newVotingDelay.toUint48();
        emit VotingDelayUpdated(oldDelay, _newVotingDelay);
    }

    function updateVotingPeriod(uint256 _newVotingPeriod) external onlyOwner {
        uint256 oldPeriod = settings.votingPeriod;
        settings.votingPeriod = _newVotingPeriod.toUint48();
        emit VotingPeriodUpdated(oldPeriod, _newVotingPeriod);
    }

    function updateProposalThresholdBps(uint256 _newProposalThresholdBps) external onlyOwner {
        uint256 oldBps = settings.proposalThresholdBps;
        settings.proposalThresholdBps = _newProposalThresholdBps.toUint16();
        emit ProposalThresholdBpsUpdated(oldBps, _newProposalThresholdBps);
    }

    function updateQuorumThresholdBps(uint256 _newQuorumVotesBps) external onlyOwner {
        uint256 oldBps = settings.quorumThresholdBps;
        settings.quorumThresholdBps = _newQuorumVotesBps.toUint16();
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

    function _authorizeUpgrade(address _newImpl) internal view override onlyOwner {
        if (!manager.isRegisteredUpgrade(_newImpl)) revert INVALID_UPGRADE(_newImpl);
    }
}
