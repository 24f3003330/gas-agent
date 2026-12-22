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
        bytes memory data = _getArgBytes(0, 20);
        assembly {
            _oldToken := mload(add(data, 20))
        }
    }

    function newToken() public pure returns (IERC20Migrateable _newToken) {
        bytes memory data = _getArgBytes(20, 20);
        address tokenAddr;
        assembly {
            tokenAddr := mload(add(data, 20))
        }
        _newToken = IERC20Migrateable(tokenAddr);
    }

    function unlockTimestamp() public pure returns (uint64 _unlockTimestamp) {
        bytes memory data = _getArgBytes(40, 8);
        assembly {
            _unlockTimestamp := mload(add(data, 32))
        }
    }

    function migrate(uint256 oldTokenAmount, address recipient) external returns (uint256 newTokenAmount) {
        if (oldTokenAmount == 0) {
            return 0;
        }

        uint64 ts = unlockTimestamp();
        if (ts != 0 && block.timestamp >= ts) {
            revert Error_AfterUnlockTimestamp();
        }

        ERC20 oldT = oldToken();
        IERC20Migrateable newT = newToken();

        oldT.safeTransferFrom(msg.sender, address(this), oldTokenAmount);

        if (ts != 0) {
            unchecked {
                lockedOldTokenBalance[recipient] += oldTokenAmount;
            }
        }

        oldT.safeApprove(address(newT), oldTokenAmount);
        newTokenAmount = newT.migrate(oldTokenAmount, recipient);
    }

    function unlock(address recipient) external returns (uint256 oldTokenAmount) {
        uint64 ts = unlockTimestamp();
        if (ts == 0 || block.timestamp < ts) {
            revert Error_BeforeUnlockTimestamp();
        }

        oldTokenAmount = lockedOldTokenBalance[msg.sender];
        if (oldTokenAmount > 0) {
            lockedOldTokenBalance[msg.sender] = 0;
            ERC20 oldT = oldToken();
            oldT.safeTransfer(recipient, oldTokenAmount);
        }
    }
}
