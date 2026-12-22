// SPDX-License-Identifier: MIT
pragma solidity 0.8.15;

import { UUPS } from "../../lib/proxy/UUPS.sol";
import { Ownable } from "../../lib/utils/Ownable.sol";
import { ERC721TokenReceiver, ERC1155TokenReceiver } from "../../lib/utils/TokenReceiver.sol";
import { SafeCast } from "../../lib/utils/SafeCast.sol";

import { TreasuryStorageV1 } from "./storage/TreasuryStorageV1.sol";
import { ITreasury } from "./ITreasury.sol";
import { IManager } from "../../manager/IManager.sol";

/// @title Treasury
/// @author Rohan Kulkarni
/// @notice A DAO's treasury and transaction executor
/// Modified from:
/// - OpenZeppelin Contracts v4.7.3 (governance/TimelockController.sol)
/// - NounsDAOExecutor.sol commit 2cbe6c7 - licensed under the BSD-3-Clause license.
contract Treasury is ITreasury, UUPS, Ownable, TreasuryStorageV1 {
    IManager private immutable manager;

    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

    function initialize(address _governor, uint256 _delay) external initializer {
        if (msg.sender != address(manager)) revert ONLY_MANAGER();
        if (_governor == address(0)) revert ADDRESS_ZERO();

        __Ownable_init(_governor);
        settings.delay = SafeCast.toUint128(_delay);
        settings.gracePeriod = 2 weeks;

        emit DelayUpdated(0, _delay);
    }

    function timestamp(bytes32 _proposalId) external view returns (uint256) {
        return timestamps[_proposalId];
    }

    function isExpired(bytes32 _proposalId) external view returns (bool) {
        unchecked {
            return block.timestamp > (timestamps[_proposalId] + settings.gracePeriod);
        }
    }

    function isQueued(bytes32 _proposalId) public view returns (bool) {
        return timestamps[_proposalId] != 0;
    }

    function isReady(bytes32 _proposalId) public view returns (bool) {
        uint256 eta = timestamps[_proposalId];
        return eta != 0 && block.timestamp >= eta;
    }

    function hashProposal(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(_targets, _values, _calldatas, _descriptionHash));
    }

    function queue(bytes32 _proposalId) external onlyOwner returns (uint256 eta) {
        if (timestamps[_proposalId] != 0) revert PROPOSAL_ALREADY_QUEUED();

        unchecked {
            eta = block.timestamp + settings.delay;
        }

        timestamps[_proposalId] = eta;
        emit TransactionScheduled(_proposalId, eta);
    }

    function execute(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) external payable onlyOwner {
        bytes32 proposalId = hashProposal(_targets, _values, _calldatas, _descriptionHash);
        uint256 eta = timestamps[proposalId];
        if (eta == 0 || block.timestamp < eta) revert EXECUTION_NOT_READY(proposalId);

        delete timestamps[proposalId];

        uint256 numTargets = _targets.length;
        unchecked {
            for (uint256 i = 0; i < numTargets; ++i) {
                (bool success, ) = _targets[i].call{ value: _values[i] }(_calldatas[i]);
                if (!success) revert EXECUTION_FAILED(i);
            }
        }

        emit TransactionExecuted(proposalId, _targets, _values, _calldatas);
    }

    function cancel(bytes32 _proposalId) external onlyOwner {
        if (timestamps[_proposalId] == 0) revert PROPOSAL_NOT_QUEUED();

        delete timestamps[_proposalId];
        emit TransactionCanceled(_proposalId);
    }

    function delay() external view returns (uint256) {
        return settings.delay;
    }

    function gracePeriod() external view returns (uint256) {
        return settings.gracePeriod;
    }

    function updateDelay(uint256 _newDelay) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();

        emit DelayUpdated(settings.delay, _newDelay);
        settings.delay = SafeCast.toUint128(_newDelay);
    }

    function updateGracePeriod(uint256 _newGracePeriod) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();

        emit GracePeriodUpdated(settings.gracePeriod, _newGracePeriod);
        settings.gracePeriod = SafeCast.toUint128(_newGracePeriod);
    }

    function onERC721Received(
        address,
        address,
        uint256,
        bytes memory
    ) public pure returns (bytes4) {
        return ERC721TokenReceiver.onERC721Received.selector;
    }

    function onERC1155Received(
        address,
        address,
        uint256,
        uint256,
        bytes memory
    ) public pure returns (bytes4) {
        return ERC1155TokenReceiver.onERC1155Received.selector;
    }

    function onERC1155BatchReceived(
        address,
        address,
        uint256[] memory,
        uint256[] memory,
        bytes memory
    ) public pure returns (bytes4) {
        return ERC1155TokenReceiver.onERC1155BatchReceived.selector;
    }

    receive() external payable {}

    function _authorizeUpgrade(address _newImpl) internal view override {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        if (!manager.isRegisteredUpgrade(_getImplementation(), _newImpl)) revert INVALID_UPGRADE(_newImpl);
    }
}
