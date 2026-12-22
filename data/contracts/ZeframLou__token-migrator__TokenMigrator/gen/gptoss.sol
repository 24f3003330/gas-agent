pragma solidity ^0.8.11;

import {Clone} from "@clones/Clone.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/utils/SafeTransferLib.sol";
import {IERC20Migrateable} from "./interfaces/IERC20Migrateable.sol";

contract TokenMigrator is Clone {
    using SafeTransferLib for ERC20;

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/
    error Error_BeforeUnlockTimestamp();
    error Error_AfterUnlockTimestamp();

    /*//////////////////////////////////////////////////////////////
                               STATE VARS
    //////////////////////////////////////////////////////////////*/
    /// @notice Mapping of user => amount of old tokens locked for them
    mapping(address => uint256) public lockedOldTokenBalance;

    /*//////////////////////////////////////////////////////////////
                               GETTERS
    //////////////////////////////////////////////////////////////*/

    /// @notice Address of the deprecated (old) token
    function oldToken() public pure returns (ERC20 _oldToken) {
        _oldToken = ERC20(_getArgAddress(0));
    }

    /// @notice Address of the new token that implements IERC20Migrateable
    function newToken() public pure returns (IERC20Migrateable _newToken) {
        _newToken = IERC20Migrateable(_getArgAddress(1));
    }

    /// @notice Timestamp after which locked tokens can be unlocked (0 = disabled)
    function unlockTimestamp() public pure returns (uint64 _unlockTimestamp) {
        _unlockTimestamp = _getArgUint64(2);
    }

    /*//////////////////////////////////////////////////////////////
                               MIGRATION
    //////////////////////////////////////////////////////////////*/

    /// @notice Migrate `oldTokenAmount` of the old token for `recipient`.
    /// @return newTokenAmount Amount of new tokens received from the new token contract.
    function migrate(uint256 oldTokenAmount, address recipient) external returns (uint256 newTokenAmount) {
        if (oldTokenAmount == 0) {
            return 0;
        }

        uint64 unlock = unlockTimestamp();
        if (unlock != 0 && block.timestamp >= unlock) {
            revert Error_AfterUnlockTimestamp();
        }

        // Pull old tokens from the caller
        ERC20 _old = oldToken();
        _old.safeTransferFrom(msg.sender, address(this), oldTokenAmount);

        // Call the new token's migrate function
        IERC20Migrateable _new = newToken();
        newTokenAmount = _new.migrate(oldTokenAmount, recipient);

        // Record locked balance if locking is enabled
        if (unlock != 0) {
            unchecked {
                lockedOldTokenBalance[recipient] += oldTokenAmount;
            }
        }
    }

    /*//////////////////////////////////////////////////////////////
                               UNLOCKING
    //////////////////////////////////////////////////////////////*/

    /// @notice Unlock previously locked old tokens for `recipient`.
    /// @return oldTokenAmount Amount of old tokens unlocked and transferred.
    function unlock(address recipient) external returns (uint256 oldTokenAmount) {
        uint64 unlock = unlockTimestamp();
        if (unlock == 0 || block.timestamp < unlock) {
            revert Error_BeforeUnlockTimestamp();
        }

        oldTokenAmount = lockedOldTokenBalance[msg.sender];
        if (oldTokenAmount != 0) {
            delete lockedOldTokenBalance[msg.sender];
            ERC20(oldToken()).safeTransfer(recipient, oldTokenAmount);
        }
    }
}
