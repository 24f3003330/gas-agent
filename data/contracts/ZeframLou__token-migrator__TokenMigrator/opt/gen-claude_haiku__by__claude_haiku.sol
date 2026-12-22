pragma solidity ^0.8.11;

import {Clone} from "@clones/Clone.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "solmate/utils/SafeTransferLib.sol";
import {IERC20Migrateable} from "./interfaces/IERC20Migrateable.sol";

contract TokenMigrator is Clone {
    using SafeTransferLib for ERC20;

    error Error_BeforeUnlockTimestamp();
    error Error_AfterUnlockTimestamp();

    /// @notice Amount of old tokens locked in this contract on behalf of each recipient.
    /// @dev Only used when the unlock timestamp is non-zero.
    mapping(address => uint256) public lockedOldTokenBalance;

    /// @notice The deprecated token being migrated from (stored in clone bytecode).
    function oldToken() public pure returns (ERC20 _oldToken) {
        _oldToken = ERC20(_getArgAddress(0));
    }

    /// @notice The token being migrated to (stored in clone bytecode).
    function newToken() public pure returns (IERC20Migrateable _newToken) {
        _newToken = IERC20Migrateable(_getArgAddress(20));
    }

    /// @notice Timestamp after which locked tokens can be unlocked (zero disables locking).
    function unlockTimestamp() public pure returns (uint64 _unlockTimestamp) {
        _unlockTimestamp = _getArgUint64(40);
    }

    /// @notice Migrates `oldTokenAmount` of old tokens from the caller into new tokens for `recipient`.
    /// @param oldTokenAmount Amount of old tokens to migrate.
    /// @param recipient Address that receives the new tokens and is credited with the locked balance.
    /// @return newTokenAmount Amount of new tokens issued, as returned by the new token's `migrate`.
    function migrate(uint256 oldTokenAmount, address recipient)
        external
        returns (uint256 newTokenAmount)
    {
        if (oldTokenAmount == 0) return 0;

        uint64 _unlockTimestamp = unlockTimestamp();

        if (_unlockTimestamp != 0) {
            // Prevent migration after the unlock period to avoid infinite migration loops.
            if (block.timestamp >= _unlockTimestamp) revert Error_AfterUnlockTimestamp();

            // Effects before interactions. Overflow is acceptable: ERC20 supplies are bounded by 2^256.
            unchecked {
                lockedOldTokenBalance[recipient] += oldTokenAmount;
            }
        }

        ERC20 _oldToken = oldToken();

        // Pull old tokens from the caller into this contract.
        _oldToken.safeTransferFrom(msg.sender, address(this), oldTokenAmount);

        // Issue new tokens to the recipient via the new token's migrate interface.
        newTokenAmount = newToken().migrate(oldTokenAmount, recipient);
    }

    /// @notice Unlocks the caller's previously locked old tokens and sends them to `recipient`.
    /// @param recipient Address that receives the unlocked old tokens.
    /// @return oldTokenAmount Amount of old tokens unlocked.
    function unlock(address recipient) external returns (uint256 oldTokenAmount) {
        uint64 _unlockTimestamp = unlockTimestamp();

        if (_unlockTimestamp == 0 || block.timestamp < _unlockTimestamp) {
            revert Error_BeforeUnlockTimestamp();
        }

        oldTokenAmount = lockedOldTokenBalance[msg.sender];

        if (oldTokenAmount != 0) {
            delete lockedOldTokenBalance[msg.sender];
            oldToken().safeTransfer(recipient, oldTokenAmount);
        }
    }
}
