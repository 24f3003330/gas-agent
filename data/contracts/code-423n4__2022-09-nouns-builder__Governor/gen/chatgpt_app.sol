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
    bytes32 public constant VOTE_TYPEHASH =
        keccak256("Vote(address voter,uint256 proposalId,uint256 support,uint256 nonce,uint256 deadline)");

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

        _initializeEIP712(string.concat(Token(_token).symbol(), " GOV"), "1");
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
        revert();
    }

    function castVote(bytes32 _proposalId, uint256 _support) external returns (uint256) {
        revert();
    }

    function castVoteWithReason(bytes32 _proposalId, uint256 _support, string memory _reason) external returns (uint256) {
        revert();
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
        revert();
    }

    function queue(bytes32 _proposalId) external returns (uint256 eta) {
        revert();
    }

    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable returns (bytes32) {
        revert();
    }

    function cancel(bytes32 _proposalId) external {
        revert();
    }

    function veto(bytes32 _proposalId) external {
        revert();
    }

    function state(bytes32 _proposalId) public view returns (ProposalState) {
        revert();
    }

    function getVotes(address _account, uint256 _timestamp) public view returns (uint256) {
        return Token(settings.token).getPastVotes(_account, _timestamp);
    }

    function proposalThreshold() public view returns (uint256) {
        return Token(settings.token).totalSupply() * settings.proposalThresholdBps / 10_000;
    }

    function quorum() public view returns (uint256) {
        return Token(settings.token).totalSupply() * settings.quorumThresholdBps / 10_000;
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
        Proposal storage p = proposals[_proposalId];
        return (p.againstVotes, p.forVotes, p.abstainVotes);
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
        settings.votingDelay = SafeCast.toUint48(_newVotingDelay);
    }

    function updateVotingPeriod(uint256 _newVotingPeriod) external onlyOwner {
        settings.votingPeriod = SafeCast.toUint48(_newVotingPeriod);
    }

    function updateProposalThresholdBps(uint256 _newProposalThresholdBps) external onlyOwner {
        settings.proposalThresholdBps = SafeCast.toUint16(_newProposalThresholdBps);
    }

    function updateQuorumThresholdBps(uint256 _newQuorumVotesBps) external onlyOwner {
        settings.quorumThresholdBps = SafeCast.toUint16(_newQuorumVotesBps);
    }

    function updateVetoer(address _newVetoer) external onlyOwner {
        if (_newVetoer == address(0)) revert ADDRESS_ZERO();
        settings.vetoer = _newVetoer;
    }

    function burnVetoer() external onlyOwner {
        settings.vetoer = address(0);
    }
}
