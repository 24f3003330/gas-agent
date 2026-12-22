pragma solidity ^0.8.11;

import {Clone} from "@clones/Clone.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/utils/SafeTransferLib.sol";
import {IERC20Migrateable} from "./interfaces/IERC20Migrateable.sol";

/// @title TokenMigrator
/// @notice Migrates balances of an old ERC20 token to a new ERC20 token, optionally
/// keeping the old tokens locked for the recipient until an unlock timestamp.
/// @dev Intended to be deployed as a clone with immutable args packed as
/// (address oldToken, address newToken, uint64 unlockTimestamp).
contract TokenMigrator is Clone {
    using SafeTransferLib for ERC20;

    /// -----------------------------------------------------------------------
    /// Errors
    /// -----------------------------------------------------------------------

    error Error_BeforeUnlockTimestamp();
    error Error_AfterUnlockTimestamp();

    /// -----------------------------------------------------------------------
    /// Storage variables
    /// -----------------------------------------------------------------------

    /// @notice The amount of old tokens locked on behalf of each account
    mapping(address => uint256) public lockedOldTokenBalance;

    /// -----------------------------------------------------------------------
    /// Immutable parameters
    /// -----------------------------------------------------------------------

    /// @notice The token being migrated from
    function oldToken() public pure returns (ERC20 _oldToken) {
        return ERC20(_getArgAddress(0));
    }

    /// @notice The token being migrated to
    function newToken() public pure returns (IERC20Migrateable _newToken) {
        return IERC20Migrateable(_getArgAddress(20));
    }

    /// @notice The time after which locked old tokens can be withdrawn.
    /// Zero means locking is disabled.
    function unlockTimestamp() public pure returns (uint64 _unlockTimestamp) {
        return _getArgUint64(40);
    }

    /// -----------------------------------------------------------------------
    /// User actions
    /// -----------------------------------------------------------------------

    /// @notice Exchanges old tokens from the caller for new tokens sent to `recipient`
    /// @param oldTokenAmount The amount of old tokens to migrate
    /// @param recipient The receiver of the new tokens, who is also credited with any locked balance
    /// @return newTokenAmount The amount of new tokens received
    function migrate(uint256 oldTokenAmount, address recipient) external returns (uint256 newTokenAmount) {
        uint256 _unlockTimestamp = _getArgUint64(40);

        // Disallowed after unlock to prevent repeatedly migrating the same old tokens.
        // A zero timestamp wraps to type(uint256).max, so it never reverts.
        unchecked {
            if (block.timestamp > _unlockTimestamp - 1) {
                revert Error_AfterUnlockTimestamp();
            }
        }

        if (oldTokenAmount == 0) {
            return 0;
        }

        if (_unlockTimestamp != 0) {
            // Cannot realistically overflow, since ERC20 supplies fit in 256 bits
            unchecked {
                lockedOldTokenBalance[recipient] += oldTokenAmount;
            }
        }

        oldToken().safeTransferFrom(msg.sender, address(this), oldTokenAmount);

        newTokenAmount = newToken().migrate(oldTokenAmount, recipient);
    }

    /// @notice Withdraws the caller's locked old tokens once the unlock timestamp is reached
    /// @param recipient The receiver of the unlocked old tokens
    /// @return oldTokenAmount The amount of old tokens unlocked
    function unlock(address recipient) external returns (uint256 oldTokenAmount) {
        // A zero timestamp wraps to type(uint256).max, so it always reverts
        unchecked {
            if (block.timestamp <= uint256(_getArgUint64(40)) - 1) {
                revert Error_BeforeUnlockTimestamp();
            }
        }

        oldTokenAmount = lockedOldTokenBalance[msg.sender];

        if (oldTokenAmount != 0) {
            // Clear the balance before the external call to block reentrancy
            delete lockedOldTokenBalance[msg.sender];

            oldToken().safeTransfer(recipient, oldTokenAmount);
        }
    }
}
