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

contract Governor is IGovernor, UUPS, Ownable, EIP712, GovernorStorageV1 {
    using SafeCast for uint256;

    /* -------------------------------------------------------------------------- */
    /*                                   Errors                                   */
    /* -------------------------------------------------------------------------- */
    error ONLY_MANAGER();
    error ADDRESS_ZERO();
    error BELOW_PROPOSAL_THRESHOLD();
    error PROPOSAL_TARGET_MISSING();
    error PROPOSAL_LENGTH_MISMATCH();
    error PROPOSAL_EXISTS(bytes32 proposalId);
    error INVALID_VOTE();
    error VOTING_NOT_STARTED();
    error ALREADY_VOTED();
    error EXPIRED_SIGNATURE();
    error INVALID_SIGNATURE();
    error PROPOSAL_UNSUCCESSFUL();
    error PROPOSAL_NOT_QUEUED(bytes32 proposalId);
    error PROPOSAL_ALREADY_EXECUTED();
    error INVALID_CANCEL();
    error ONLY_VETOER();
    error INVALID_UPGRADE(address newImpl);

    /* -------------------------------------------------------------------------- */
    /*                               Constants & Types                             */
    /* -------------------------------------------------------------------------- */
    bytes32 public constant VOTE_TYPEHASH =
        keccak256(
            "Vote(address voter,uint256 proposalId,uint256 support,uint256 nonce,uint256 deadline)"
        );

    /* -------------------------------------------------------------------------- */
    /*                               Constructor & Init                             */
    /* -------------------------------------------------------------------------- */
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
        settings.votingDelay = uint48(_votingDelay);
        settings.votingPeriod = uint48(_votingPeriod);
        settings.proposalThresholdBps = uint16(_proposalThresholdBps);
        settings.quorumThresholdBps = uint16(_quorumThresholdBps);

        // Initialize EIP-712 domain: "<TokenSymbol> GOV", version "1"
        string memory tokenSymbol = Token(_token).symbol();
        _initializeEIP712(string(abi.encodePacked(tokenSymbol, " GOV")), "1");

        // Transfer ownership to the treasury
        _transferOwnership(_treasury);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Helper Functions                               */
    /* -------------------------------------------------------------------------- */
    function _initializeEIP712(string memory name, string memory version) internal {
        // EIP712 constructor logic (the base contract may already have an initializer)
        // The imported EIP712 contract from OpenZeppelin expects an initializer call.
        // We'll call its internal initializer.
        __EIP712_init(name, version);
    }

    function _currentTotalSupply() internal view returns (uint256) {
        return Token(settings.token).totalSupply();
    }

    function _currentProposalThreshold() internal view returns (uint256) {
        return (_currentTotalSupply() * settings.proposalThresholdBps) / 10_000;
    }

    function _currentQuorum() internal view returns (uint256) {
        return (_currentTotalSupply() * settings.quorumThresholdBps) / 10_000;
    }

    function _proposalState(bytes32 proposalId) internal view returns (ProposalState) {
        Proposal storage prop = proposals[proposalId];
        if (prop.voteStart == 0) revert PROPOSAL_DOES_NOT_EXIST();

        if (prop.executed) return ProposalState.Executed;
        if (prop.canceled) return ProposalState.Canceled;
        if (prop.vetoed) return ProposalState.Vetoed;

        uint256 nowTs = block.timestamp;
        if (nowTs < prop.voteStart) return ProposalState.Pending;
        if (nowTs < prop.voteEnd) return ProposalState.Active;

        // voting finished
        if (prop.forVotes < prop.againstVotes || prop.forVotes < prop.quorumVotes) {
            return ProposalState.Defeated;
        }

        // succeeded but not yet queued
        if (Treasury(settings.treasury).timestamp(proposalId) == 0) {
            return ProposalState.Succeeded;
        }

        // queued
        if (Treasury(settings.treasury).isExpired(proposalId)) {
            return ProposalState.Expired;
        }

        return ProposalState.Queued;
    }

    function _castVote(
        address voter,
        bytes32 proposalId,
        uint256 support,
        string memory reason
    ) internal returns (uint256) {
        if (support > 2) revert INVALID_VOTE();

        ProposalState currentState = _proposalState(proposalId);
        if (currentState != ProposalState.Active) revert VOTING_NOT_STARTED();

        if (hasVoted[proposalId][voter]) revert ALREADY_VOTED();

        uint256 weight = Token(settings.token).getPastVotes(voter, proposals[proposalId].timeCreated);
        if (weight == 0) {
            // still record that the voter has voted (zero weight)
        }

        hasVoted[proposalId][voter] = true;

        if (support == 0) {
            proposals[proposalId].againstVotes += uint32(weight);
        } else if (support == 1) {
            proposals[proposalId].forVotes += uint32(weight);
        } else {
            proposals[proposalId].abstainVotes += uint32(weight);
        }

        emit VoteCast(voter, proposalId, support, weight, reason);
        return weight;
    }

    /* -------------------------------------------------------------------------- */
    /*                               External Functions                             */
    /* -------------------------------------------------------------------------- */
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
        if (
            _targets.length != _values.length ||
            _targets.length != _calldatas.length
        ) revert PROPOSAL_LENGTH_MISMATCH();

        uint256 votingPower = Token(settings.token).getPastVotes(
            msg.sender,
            block.timestamp - 1
        );
        if (votingPower < _currentProposalThreshold()) revert BELOW_PROPOSAL_THRESHOLD();

        bytes32 descriptionHash = keccak256(bytes(_description));
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, descriptionHash);

        if (proposals[proposalId].voteStart != 0) revert PROPOSAL_EXISTS(proposalId);

        uint256 snapshot = block.timestamp + settings.votingDelay;
        uint256 deadline = snapshot + settings.votingPeriod;

        proposals[proposalId] = Proposal({
            voteStart: uint32(snapshot),
            voteEnd: uint32(deadline),
            proposalThreshold: uint32(_currentProposalThreshold()),
            quorumVotes: uint32(_currentQuorum()),
            proposer: msg.sender,
            timeCreated: uint32(block.timestamp),
            forVotes: 0,
            againstVotes: 0,
            abstainVotes: 0,
            executed: false,
            canceled: false,
            vetoed: false
        });

        emit ProposalCreated(
            proposalId,
            _targets,
            _values,
            _calldatas,
            _description,
            descriptionHash,
            proposals[proposalId]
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
            abi.encode(
                VOTE_TYPEHASH,
                _voter,
                _proposalId,
                _support,
                nonces[_voter],
                _deadline
            )
        );
        bytes32 hash = _hashTypedDataV4(structHash);
        address signer = ecrecover(hash, _v, _r, _s);
        if (signer == address(0) || signer != _voter) revert INVALID_SIGNATURE();

        nonces[_voter] += 1;
        return _castVote(_voter, _proposalId, _support, "");
    }

    function queue(bytes32 _proposalId) external returns (uint256 eta) {
        if (_proposalState(_proposalId) != ProposalState.Succeeded) revert PROPOSAL_UNSUCCESSFUL();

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
        if (_proposalState(proposalId) != ProposalState.Queued) revert PROPOSAL_NOT_QUEUED(proposalId);

        proposals[proposalId].executed = true;
        Treasury(settings.treasury).execute{value: msg.value}(
            _targets,
            _values,
            _calldatas,
            _descriptionHash
        );

        emit ProposalExecuted(proposalId);
        return proposalId;
    }

    function cancel(bytes32 _proposalId) external {
        Proposal storage prop = proposals[_proposalId];
        if (prop.executed) revert PROPOSAL_ALREADY_EXECUTED();

        if (msg.sender != prop.proposer) {
            uint256 proposerPower = Token(settings.token).getPastVotes(
                prop.proposer,
                block.timestamp
            );
            if (proposerPower >= _currentProposalThreshold()) revert INVALID_CANCEL();
        }

        prop.canceled = true;
        // If queued, cancel in treasury
        if (Treasury(settings.treasury).isQueued(_proposalId)) {
            Treasury(settings.treasury).cancel(_proposalId);
        }

        emit ProposalCanceled(_proposalId);
    }

    function veto(bytes32 _proposalId) external {
        if (msg.sender != settings.vetoer) revert ONLY_VETOER();

        Proposal storage prop = proposals[_proposalId];
        if (prop.executed) revert PROPOSAL_ALREADY_EXECUTED();

        prop.vetoed = true;
        if (Treasury(settings.treasury).isQueued(_proposalId)) {
            Treasury(settings.treasury).cancel(_proposalId);
        }

        emit ProposalVetoed(_proposalId);
    }

    function state(bytes32 _proposalId) public view returns (ProposalState) {
        return _proposalState(_proposalId);
    }

    function getVotes(address _account, uint256 _timestamp) public view returns (uint256) {
        return Token(settings.token).getPastVotes(_account, _timestamp);
    }

    function proposalThreshold() public view returns (uint256) {
        return _currentProposalThreshold();
    }

    function quorum() public view returns (uint256) {
        return _currentQuorum();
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

    function proposalVotes(bytes32 _proposalId)
        external
        view
        returns (
            uint256 againstVotes,
            uint256 forVotes,
            uint256 abstainVotes
        )
    {
        Proposal storage prop = proposals[_proposalId];
        return (prop.againstVotes, prop.forVotes, prop.abstainVotes);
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

    /* -------------------------------------------------------------------------- */
    /*                               Owner Functions                               */
    /* -------------------------------------------------------------------------- */
    function updateVotingDelay(uint256 _newVotingDelay) external onlyOwner {
        uint256 oldDelay = settings.votingDelay;
        settings.votingDelay = uint48(_newVotingDelay);
        emit VotingDelayUpdated(oldDelay, _newVotingDelay);
    }

    function updateVotingPeriod(uint256 _newVotingPeriod) external onlyOwner {
        uint256 oldPeriod = settings.votingPeriod;
        settings.votingPeriod = uint48(_newVotingPeriod);
        emit VotingPeriodUpdated(oldPeriod, _newVotingPeriod);
    }

    function updateProposalThresholdBps(uint256 _newProposalThresholdBps) external onlyOwner {
        uint256 oldBps = settings.proposalThresholdBps;
        settings.proposalThresholdBps = uint16(_newProposalThresholdBps);
        emit ProposalThresholdBpsUpdated(oldBps, _newProposalThresholdBps);
    }

    function updateQuorumThresholdBps(uint256 _newQuorumVotesBps) external onlyOwner {
        uint256 oldBps = settings.quorumThresholdBps;
        settings.quorumThresholdBps = uint16(_newQuorumVotesBps);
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

    /* -------------------------------------------------------------------------- */
    /*                               Upgrade Logic                                 */
    /* -------------------------------------------------------------------------- */
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {
        if (!manager.isRegisteredUpgrade(newImplementation)) revert INVALID_UPGRADE(newImplementation);
    }
}
