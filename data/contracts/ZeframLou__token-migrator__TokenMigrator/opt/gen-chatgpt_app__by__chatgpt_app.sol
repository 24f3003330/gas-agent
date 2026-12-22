pragma solidity ^0.8.11;

import {Clone} from "@clones/Clone.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/utils/SafeTransferLib.sol";
import {IERC20Migrateable} from "./interfaces/IERC20Migrateable.sol";

contract TokenMigrator is Clone {
    using SafeTransferLib for ERC20;

    error Error_BeforeUnlockTimestamp();
    error Error_AfterUnlockTimestamp();

    mapping(address => uint256) public lockedOldTokenBalance;

    function oldToken() public pure returns (ERC20 _oldToken) {
        return ERC20(_getArgAddress(0));
    }

    function newToken() public pure returns (IERC20Migrateable _newToken) {
        return IERC20Migrateable(_getArgAddress(20));
    }

    function unlockTimestamp() public pure returns (uint64 _unlockTimestamp) {
        return _getArgUint64(40);
    }

    function migrate(uint256 oldTokenAmount, address recipient)
        external
        returns (uint256 newTokenAmount)
    {
        if (oldTokenAmount == 0) return 0;

        uint64 timestamp = _getArgUint64(40);
        if (timestamp != 0 && block.timestamp >= timestamp) {
            revert Error_AfterUnlockTimestamp();
        }

        ERC20(_getArgAddress(0)).safeTransferFrom(
            msg.sender,
            address(this),
            oldTokenAmount
        );

        if (timestamp != 0) {
            unchecked {
                lockedOldTokenBalance[recipient] += oldTokenAmount;
            }
        }

        newTokenAmount = IERC20Migrateable(_getArgAddress(20)).migrate(
            oldTokenAmount,
            recipient
        );
    }

    function unlock(address recipient) external returns (uint256 oldTokenAmount) {
        uint64 timestamp = _getArgUint64(40);
        if (timestamp == 0 || block.timestamp < timestamp) {
            revert Error_BeforeUnlockTimestamp();
        }

        oldTokenAmount = lockedOldTokenBalance[msg.sender];
        if (oldTokenAmount != 0) {
            delete lockedOldTokenBalance[msg.sender];
            ERC20(_getArgAddress(0)).safeTransfer(recipient, oldTokenAmount);
        }
    }
}
