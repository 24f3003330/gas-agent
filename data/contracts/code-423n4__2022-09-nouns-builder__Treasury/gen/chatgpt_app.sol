pragma solidity 0.8.15;

import { UUPS } from "../../lib/proxy/UUPS.sol";
import { Ownable } from "../../lib/utils/Ownable.sol";
import { ERC721TokenReceiver, ERC1155TokenReceiver } from "../../lib/utils/TokenReceiver.sol";
import { SafeCast } from "../../lib/utils/SafeCast.sol";
import { TreasuryStorageV1 } from "./storage/TreasuryStorageV1.sol";
import { ITreasury } from "./ITreasury.sol";
import { IManager } from "../../manager/IManager.sol";

contract Treasury is ITreasury, UUPS, Ownable, TreasuryStorageV1 {
    using SafeCast for uint256;

    constructor(address _manager) payable initializer {
        manager = _manager;
    }

    function initialize(address _governor, uint256 _delay) external initializer {
        if (msg.sender != manager) revert ONLY_MANAGER();
        if (_governor == address(0)) revert ADDRESS_ZERO();

        _transferOwnership(_governor);
        settings.delay = _delay.toUint128();
        settings.gracePeriod = 2 weeks;
        emit DelayUpdated(0, _delay);
    }

    function timestamp(bytes32 _proposalId) external view returns (uint256) {
        return timestamps[_proposalId];
    }

    function isExpired(bytes32 _proposalId) external view returns (bool) {
        uint256 eta = timestamps[_proposalId];
        return eta != 0 && block.timestamp > eta + settings.gracePeriod;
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
        if (isQueued(_proposalId)) revert PROPOSAL_ALREADY_QUEUED();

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
        if (!isReady(proposalId) || isExpired(proposalId)) {
            revert EXECUTION_NOT_READY(proposalId);
        }

        delete timestamps[proposalId];

        for (uint256 i = 0; i < _targets.length; ) {
            (bool success, ) = _targets[i].call{ value: _values[i] }(_calldatas[i]);
            if (!success) revert EXECUTION_FAILED(i);
            unchecked {
                ++i;
            }
        }

        emit TransactionExecuted(proposalId, _targets, _values, _calldatas);
    }

    function cancel(bytes32 _proposalId) external onlyOwner {
        if (!isQueued(_proposalId)) revert PROPOSAL_NOT_QUEUED();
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
        uint256 oldDelay = settings.delay;
        settings.delay = _newDelay.toUint128();
        emit DelayUpdated(oldDelay, _newDelay);
    }

    function updateGracePeriod(uint256 _newGracePeriod) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        uint256 oldGracePeriod = settings.gracePeriod;
        settings.gracePeriod = _newGracePeriod.toUint128();
        emit GracePeriodUpdated(oldGracePeriod, _newGracePeriod);
    }

    function onERC721Received(address, address, uint256, bytes memory) public pure returns (bytes4) {
        return ERC721TokenReceiver.onERC721Received.selector;
    }

    function onERC1155Received(address, address, uint256, uint256, bytes memory) public pure returns (bytes4) {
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

    function _authorizeUpgrade(address _newImpl) internal override {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        if (!IManager(manager).isValidUpgrade(address(this), _newImpl)) {
            revert INVALID_UPGRADE(_newImpl);
        }
    }
}
