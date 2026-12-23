pragma solidity 0.8.15;

import { UUPS } from "../../lib/proxy/UUPS.sol";
import { Ownable } from "../../lib/utils/Ownable.sol";
import { ERC721TokenReceiver, ERC1155TokenReceiver } from "../../lib/utils/TokenReceiver.sol";
import { SafeCast } from "../../lib/utils/SafeCast.sol";
import { TreasuryStorageV1 } from "./storage/TreasuryStorageV1.sol";
import { ITreasury } from "./ITreasury.sol";
import { IManager } from "../../manager/IManager.sol";

contract Treasury is ITreasury, UUPS, Ownable, TreasuryStorageV1, ERC721TokenReceiver, ERC1155TokenReceiver {
    /* -------------------------------------------------------------------------- */
    /*                               Constructor                                 */
    /* -------------------------------------------------------------------------- */
    constructor(address _manager) payable {
        manager = _manager;
    }

    /* -------------------------------------------------------------------------- */
    /*                               Initializer                                   */
    /* -------------------------------------------------------------------------- */
    function initialize(address _governor, uint256 _delay) external initializer {
        if (msg.sender != manager) revert ONLY_MANAGER();
        if (_governor == address(0)) revert ADDRESS_ZERO();

        _transferOwnership(_governor);
        settings.delay = SafeCast.toUint128(_delay);
        settings.gracePeriod = 2 weeks; // 1,209,600 seconds

        emit DelayUpdated(0, _delay);
    }

    /* -------------------------------------------------------------------------- */
    /*                               View Functions                                */
    /* -------------------------------------------------------------------------- */
    function timestamp(bytes32 _proposalId) external view returns (uint256) {
        return timestamps[_proposalId];
    }

    function isExpired(bytes32 _proposalId) external view returns (bool) {
        uint256 ts = timestamps[_proposalId];
        if (ts == 0) return false;
        unchecked {
            return block.timestamp > ts + settings.gracePeriod;
        }
    }

    function isQueued(bytes32 _proposalId) public view returns (bool) {
        return timestamps[_proposalId] != 0;
    }

    function isReady(bytes32 _proposalId) public view returns (bool) {
        uint256 ts = timestamps[_proposalId];
        return ts != 0 && block.timestamp >= ts;
    }

    function hashProposal(
        address[] calldata _targets,
        uint256[] calldata _values,
        bytes[] calldata _calldatas,
        bytes32 _descriptionHash
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(_targets, _values, _calldatas, _descriptionHash));
    }

    function delay() external view returns (uint256) {
        return uint256(settings.delay);
    }

    function gracePeriod() external view returns (uint256) {
        return uint256(settings.gracePeriod);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Queue / Execute                               */
    /* -------------------------------------------------------------------------- */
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
        if (!isReady(proposalId)) revert EXECUTION_NOT_READY(proposalId);

        // Clean up before external calls to prevent re-entrancy issues
        delete timestamps[proposalId];

        uint256 length = _targets.length;
        require(_values.length == length && _calldatas.length == length, "Mismatched array lengths");

        for (uint256 i = 0; i < length; ) {
            (bool success, ) = _targets[i].call{value: _values[i]}(_calldatas[i]);
            if (!success) revert EXECUTION_FAILED(i);
            unchecked {
                ++i;
            }
        }

        emit TransactionExecuted(proposalId, _targets, _values, _calldatas);
    }

    function cancel(bytes32 _proposalId) external onlyOwner {
        if (timestamps[_proposalId] == 0) revert PROPOSAL_NOT_QUEUED();
        delete timestamps[_proposalId];
        emit TransactionCanceled(_proposalId);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Update Settings                               */
    /* -------------------------------------------------------------------------- */
    function updateDelay(uint256 _newDelay) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        uint128 oldDelay = settings.delay;
        settings.delay = SafeCast.toUint128(_newDelay);
        emit DelayUpdated(oldDelay, _newDelay);
    }

    function updateGracePeriod(uint256 _newGracePeriod) external {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        uint128 oldGrace = settings.gracePeriod;
        settings.gracePeriod = SafeCast.toUint128(_newGracePeriod);
        emit GracePeriodUpdated(oldGrace, _newGracePeriod);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Token Receivers                               */
    /* -------------------------------------------------------------------------- */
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

    /* -------------------------------------------------------------------------- */
    /*                               Upgrade Logic                                 */
    /* -------------------------------------------------------------------------- */
    function _authorizeUpgrade(address _newImpl) internal override {
        if (msg.sender != address(this)) revert ONLY_TREASURY();
        if (!IManager(manager).isValidUpgrade(address(this), _newImpl)) revert INVALID_UPGRADE(_newImpl);
    }
}
