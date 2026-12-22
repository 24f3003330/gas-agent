// SPDX-License-Identifier: MIT
pragma solidity 0.8.15;

import { UUPS } from "../../lib/proxy/UUPS.sol";
import { Ownable } from "../../lib/utils/Ownable.sol";
import { ERC721TokenReceiver, ERC1155TokenReceiver } from "../../lib/utils/TokenReceiver.sol";

import { TreasuryStorageV1 } from "./storage/TreasuryStorageV1.sol";
import { ITreasury } from "./ITreasury.sol";
import { IManager } from "../../manager/IManager.sol";

/// @title Treasury
/// @author Rohan Kulkarni
/// @notice A DAO's treasury and transaction executor
contract Treasury is ITreasury, UUPS, Ownable, TreasuryStorageV1 {
    /// @dev The contract upgrade manager
    IManager private immutable manager;

    /// @param _manager The contract upgrade manager address
    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

    /// @notice Initializes an instance of a DAO's treasury
    /// @param _governor The DAO's governor address
    /// @param _delay The time delay to execute a queued transaction
    function initialize(address _governor, uint256 _delay) external initializer {
        if (msg.sender != address(manager)) revert ONLY_MANAGER();
        if (_governor == address(0)) revert ADDRESS_ZERO();

        __Ownable_init(_governor);

        settings.delay = uint128(_delay);
        settings.gracePeriod = uint128(2 weeks);

        emit DelayUpdated(0, _delay);
    }

    /// @notice The timestamp that a proposal is valid to execute
    function timestamp(bytes32 _proposalId) external view returns (uint256) {
        return timestamps[_proposalId];
    }

    /// @notice If a queued proposal can no longer be executed
    function isExpired(bytes32 _proposalId) external view returns (bool) {
        unchecked {
            return block.timestamp > (timestamps[_proposalId] + settings.gracePeriod);
        }
    }

    /// @notice If a proposal is queued
    function isQueued(bytes32 _proposalId) public view returns (bool) {
        return timestamps[_proposalId] != 0;
    }

    /// @notice If a proposal is ready to execute (does not consider expiration)
    function isReady(bytes32 _proposalId) public view returns (bool) {
        return timestamps[_proposalId] != 0 && block.timestamp >= timestamps[_proposalId];
    }

    /// @notice Hashes a proposal's details into its proposal id
    function hashProposal(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(_targets, _values, _calldatas, _descriptionHash));
    }

    /// @notice Schedules a proposal for execution
    function queue(bytes32 _proposalId) external onlyOwner returns (uint256 eta) {
        if (isQueued(_proposalId)) revert PROPOSAL_ALREADY_QUEUED();

        unchecked {
            eta = block.timestamp + settings.delay;
        }

        timestamps[_proposalId] = eta;

        emit TransactionScheduled(_proposalId, eta);
    }

    /// @notice Executes a queued proposal
    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable onlyOwner {
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, _descriptionHash);

        if (!isReady(proposalId)) revert EXECUTION_NOT_READY(proposalId);

        delete timestamps[proposalId];

        uint256 numTargets = _targets.length;
        unchecked {
            for (uint256 i = 0; i < numTargets; ++i) {
                (bool success, ) = _targets[i].call{value: _values[i]}(_calldatas[i]);
                if (!success) revert EXECUTION_FAILED(i);
            }
        }

        emit TransactionExecuted(proposalId, _targets, _values, _calldatas);
    }

    /// @notice Removes a queued proposal
    function cancel(bytes32 _proposalId) external onlyOwner {
        if (!isQueued(_proposalId)) revert PROPOSAL_NOT_QUEUED();

        delete timestamps[_proposalId];

        emit TransactionCanceled(_proposalId);
    }

    /// @notice The time delay to execute a queued transaction
    function delay() external view returns (uint256) {
        return settings.delay;
    }

    /// @notice The time period to execute a proposal
    function gracePeriod() external view returns (uint256) {
        return settings.gracePeriod;
    }

    /// @notice Updates the transaction delay
    function updateDelay(uint256 _newDelay) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();

        emit DelayUpdated(settings.delay, _newDelay);
        settings.delay = uint128(_newDelay);
    }

    /// @notice Updates the execution grace period
    function updateGracePeriod(uint256 _newGracePeriod) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();

        emit GracePeriodUpdated(settings.gracePeriod, _newGracePeriod);
        settings.gracePeriod = uint128(_newGracePeriod);
    }

    /// @dev Accepts all ERC-721 transfers
    function onERC721Received(
        address,
        address,
        uint256,
        bytes memory
    ) public pure returns (bytes4) {
        return ERC721TokenReceiver.onERC721Received.selector;
    }

    /// @dev Accepts all ERC-1155 single id transfers
    function onERC1155Received(
        address,
        address,
        uint256,
        uint256,
        bytes memory
    ) public pure returns (bytes4) {
        return ERC1155TokenReceiver.onERC1155Received.selector;
    }

    /// @dev Accept all ERC-1155 batch id transfers
    function onERC1155BatchReceived(
        address,
        address,
        uint256[] memory,
        uint256[] memory,
        bytes memory
    ) public pure returns (bytes4) {
        return ERC1155TokenReceiver.onERC1155BatchReceived.selector;
    }

    /// @dev Accepts ETH transfers
    receive() external payable {}

    /// @notice Ensures the caller is authorized to upgrade the contract and that the new implementation is valid
    function _authorizeUpgrade(address _newImpl) internal view override {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        if (!manager.isRegisteredUpgrade(_getImplementation(), _newImpl)) revert INVALID_UPGRADE(_newImpl);
    }
}
