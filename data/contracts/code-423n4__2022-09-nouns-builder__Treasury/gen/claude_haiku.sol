pragma solidity 0.8.15;
import { UUPS } from "../../lib/proxy/UUPS.sol";
import { Ownable } from "../../lib/utils/Ownable.sol";
import { ERC721TokenReceiver, ERC1155TokenReceiver } from "../../lib/utils/TokenReceiver.sol";
import { SafeCast } from "../../lib/utils/SafeCast.sol";
import { TreasuryStorageV1 } from "./storage/TreasuryStorageV1.sol";
import { ITreasury } from "./ITreasury.sol";
import { IManager } from "../../manager/IManager.sol";

contract Treasury is ITreasury, UUPS, Ownable, TreasuryStorageV1 {
    /// @notice The contract upgrade manager used to validate upgrades and initialization
    IManager public immutable manager;

    /// @notice Initializes the immutable manager reference
    /// @param _manager The address of the contract upgrade manager
    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

    /// @notice Initializes the treasury instance
    /// @param _governor The address to be granted ownership
    /// @param _delay The initial execution delay
    function initialize(address _governor, uint256 _delay) external initializer {
        if (msg.sender != address(manager)) revert ONLY_MANAGER();
        if (_governor == address(0)) revert ADDRESS_ZERO();

        _transferOwnership(_governor);

        settings.delay = SafeCast.toUint128(_delay);
        settings.gracePeriod = uint128(1209600); // 2 weeks

        emit DelayUpdated(0, _delay);
    }

    /// @notice Returns the timestamp at which a proposal becomes executable, or 0 if not queued
    /// @param _proposalId The ID of the proposal
    function timestamp(bytes32 _proposalId) external view returns (uint256) {
        return timestamps[_proposalId];
    }

    /// @notice Returns true if the current time is past the execution timestamp plus grace period
    /// @param _proposalId The ID of the proposal
    function isExpired(bytes32 _proposalId) external view returns (bool) {
        unchecked {
            return block.timestamp > timestamps[_proposalId] + settings.gracePeriod;
        }
    }

    /// @notice Returns true if the proposal is currently queued
    /// @param _proposalId The ID of the proposal
    function isQueued(bytes32 _proposalId) public view returns (bool) {
        return timestamps[_proposalId] != 0;
    }

    /// @notice Returns true if the proposal is queued and its delay has elapsed
    /// @param _proposalId The ID of the proposal
    function isReady(bytes32 _proposalId) public view returns (bool) {
        uint256 eta = timestamps[_proposalId];
        return eta != 0 && block.timestamp >= eta;
    }

    /// @notice Computes the unique identifier for a proposal
    /// @param _targets Target addresses
    /// @param _values ETH values for each call
    /// @param _calldatas Calldata for each call
    /// @param _descriptionHash Hash of the proposal description
    function hashProposal(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(_targets, _values, _calldatas, _descriptionHash));
    }

    /// @notice Schedules a proposal for execution after the delay
    /// @param _proposalId The ID of the proposal to queue
    /// @return eta The timestamp at which the proposal becomes ready
    function queue(bytes32 _proposalId) external onlyOwner returns (uint256 eta) {
        if (timestamps[_proposalId] != 0) revert PROPOSAL_ALREADY_QUEUED();

        unchecked {
            eta = block.timestamp + settings.delay;
        }
        timestamps[_proposalId] = eta;

        emit TransactionScheduled(_proposalId, eta);
    }

    /// @notice Executes a queued proposal
    /// @param _targets Target addresses
    /// @param _values ETH values for each call
    /// @param _calldatas Calldata for each call
    /// @param _descriptionHash Hash of the proposal description
    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable onlyOwner {
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, _descriptionHash);

        if (!isReady(proposalId)) revert EXECUTION_NOT_READY(proposalId);

        delete timestamps[proposalId];

        uint256 len = _targets.length;
        for (uint256 i; i < len; ) {
            (bool success, ) = _targets[i].call{ value: _values[i] }(_calldatas[i]);
            if (!success) revert EXECUTION_FAILED(i);

            unchecked {
                ++i;
            }
        }

        emit TransactionExecuted(proposalId, _targets, _values, _calldatas);
    }

    /// @notice Cancels a queued proposal
    /// @param _proposalId The ID of the proposal to cancel
    function cancel(bytes32 _proposalId) external onlyOwner {
        if (timestamps[_proposalId] == 0) revert PROPOSAL_NOT_QUEUED();

        delete timestamps[_proposalId];

        emit TransactionCanceled(_proposalId);
    }

    /// @notice Returns the current execution delay
    function delay() external view returns (uint256) {
        return settings.delay;
    }

    /// @notice Returns the current execution grace period
    function gracePeriod() external view returns (uint256) {
        return settings.gracePeriod;
    }

    /// @notice Updates the execution delay; must be called by the treasury itself
    /// @param _newDelay The new delay value
    function updateDelay(uint256 _newDelay) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();

        emit DelayUpdated(settings.delay, _newDelay);

        settings.delay = SafeCast.toUint128(_newDelay);
    }

    /// @notice Updates the execution grace period; must be called by the treasury itself
    /// @param _newGracePeriod The new grace period value
    function updateGracePeriod(uint256 _newGracePeriod) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();

        emit GracePeriodUpdated(settings.gracePeriod, _newGracePeriod);

        settings.gracePeriod = SafeCast.toUint128(_newGracePeriod);
    }

    /// @notice Accepts ERC-721 token transfers
    function onERC721Received(
        address,
        address,
        uint256,
        bytes memory
    ) public pure returns (bytes4) {
        return bytes4(0x150b7a02); // onERC721Received(address,address,uint256,bytes)
    }

    /// @notice Accepts single ERC-1155 token transfers
    function onERC1155Received(
        address,
        address,
        uint256,
        uint256,
        bytes memory
    ) public pure returns (bytes4) {
        return bytes4(0xf23a6e61); // onERC1155Received(address,address,uint256,uint256,bytes)
    }

    /// @notice Accepts batch ERC-1155 token transfers
    function onERC1155BatchReceived(
        address,
        address,
        uint256[] memory,
        uint256[] memory,
        bytes memory
    ) public pure returns (bytes4) {
        return bytes4(0xbc197c81); // onERC1155BatchReceived(address,address,uint256[],uint256[],bytes)
    }

    /// @notice Accepts raw ETH transfers
    receive() external payable {}

    /// @notice Authorizes an upgrade; only callable by the treasury itself and must be a registered upgrade
    /// @param _newImpl The address of the new implementation
    function _authorizeUpgrade(address _newImpl) internal override {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        if (!manager.isRegisteredUpgrade(_getImplementation(), _newImpl))
            revert INVALID_UPGRADE(_newImpl);
    }
}
