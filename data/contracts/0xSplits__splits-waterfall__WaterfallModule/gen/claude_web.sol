// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.17;

import {Clone} from "solady/utils/Clone.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

/// @title WaterfallModule
/// @notice Distributes a single asset (ETH or one ERC20) to an ordered list of recipients.
/// Earlier recipients are paid in full up to their cumulative threshold before later ones;
/// the last recipient receives the residual. Supports push and pull (escrow) flows.
/// @dev Designed to be deployed as a clone with immutable args laid out as:
/// [0,20) token | [20,40) nonWaterfallRecipient | [40,48) numTranches (uint64)
/// | [48, 48 + 20n) recipients | [48 + 20n, 48 + 20n + 32(n-1)) thresholds
contract WaterfallModule is Clone {
    using SafeTransferLib for address;

    /// -----------------------------------------------------------------------
    /// errors
    /// -----------------------------------------------------------------------

    /// Invalid token recovery: token is the waterfall token
    error InvalidTokenRecovery_WaterfallToken();

    /// Invalid token recovery: recipient is not authorized
    error InvalidTokenRecovery_InvalidRecipient();

    /// Invalid distribution: total distributed funds exceed uint128 max
    error InvalidDistribution_TooLarge();

    /// -----------------------------------------------------------------------
    /// events
    /// -----------------------------------------------------------------------

    /// Emitted after each successful ETH transfer to proxy
    event ReceiveETH(uint256 amount);

    /// Emitted after funds are waterfall'd to recipients
    event WaterfallFunds(
        address[] recipients,
        uint256[] payouts,
        uint256 pullFlowFlag
    );

    /// Emitted after non-waterfall'd tokens are recovered to a recipient
    event RecoverNonWaterfallFunds(
        address nonWaterfallToken,
        address recipient,
        uint256 amount
    );

    /// Emitted after a recipient withdraws their pulled balance
    event Withdrawal(address account, uint256 amount);

    /// -----------------------------------------------------------------------
    /// constants
    /// -----------------------------------------------------------------------

    uint256 internal constant PUSH = 0;
    uint256 internal constant PULL = 1;

    uint256 internal constant ADDRESS_BYTES = 20;
    uint256 internal constant UINT256_BYTES = 32;

    // immutable-args offsets
    uint256 internal constant TOKEN_OFFSET = 0;
    uint256 internal constant NON_WATERFALL_RECIPIENT_OFFSET = 20;
    uint256 internal constant TRANCHE_SIZE_OFFSET = 40;
    uint256 internal constant RECIPIENTS_OFFSET = 48;

    /// -----------------------------------------------------------------------
    /// storage
    /// -----------------------------------------------------------------------

    /// -----------------------------------------------------------------------
    /// storage - cwia offset helpers
    /// -----------------------------------------------------------------------

    /// Address of ERC20 to waterfall (0x0 used for ETH)
    /// @dev equivalent to address public immutable token;
    function token() public pure returns (address) {
        return _getArgAddress(TOKEN_OFFSET);
    }

    /// Address to recover non-waterfall tokens to
    /// @dev equivalent to address public immutable nonWaterfallRecipient;
    function nonWaterfallRecipient() public pure returns (address) {
        return _getArgAddress(NON_WATERFALL_RECIPIENT_OFFSET);
    }

    /// Number of waterfall tranches (i.e. recipients)
    /// @dev equivalent to uint256 internal immutable numTranches;
    function numTranches() internal pure returns (uint256) {
        return _getArgUint64(TRANCHE_SIZE_OFFSET);
    }

    /// -----------------------------------------------------------------------
    /// storage - mutables
    /// -----------------------------------------------------------------------

    /// Amount of distributed waterfall token
    uint128 public distributedFunds;

    /// Amount of active balances set aside for pulls
    uint128 public fundsPendingWithdrawal;

    /// Mapping to Recipient balances for pulls
    mapping(address => uint256) internal pullBalances;

    /// -----------------------------------------------------------------------
    /// constructor
    /// -----------------------------------------------------------------------

    constructor() {}

    /// -----------------------------------------------------------------------
    /// functions
    /// -----------------------------------------------------------------------

    /// -----------------------------------------------------------------------
    /// functions - public & external
    /// -----------------------------------------------------------------------

    /// Waterfalls the current balance, pushing funds to recipients
    function waterfallFunds() external payable {
        _waterfallFunds(PUSH);
    }

    /// Waterfalls the current balance, crediting recipients' pull balances
    function waterfallFundsPull() external payable {
        _waterfallFunds(PULL);
    }

    /// Recover non-waterfall'd tokens (or ETH) to a recipient
    /// @param nonWaterfallToken Token to recover (0x0 for ETH)
    /// @param recipient Address to receive the recovered funds
    function recoverNonWaterfallFunds(
        address nonWaterfallToken,
        address recipient
    ) external payable {
        if (nonWaterfallToken == token()) {
            revert InvalidTokenRecovery_WaterfallToken();
        }

        address _nonWaterfallRecipient = nonWaterfallRecipient();
        if (_nonWaterfallRecipient == address(0)) {
            // recipient must be one of the waterfall recipients
            (address[] memory recipients, ) = getTranches();
            uint256 length = recipients.length;
            bool validRecipient;
            for (uint256 i; i < length; ) {
                if (recipients[i] == recipient) {
                    validRecipient = true;
                    break;
                }
                unchecked {
                    ++i;
                }
            }
            if (!validRecipient) revert InvalidTokenRecovery_InvalidRecipient();
        } else if (recipient != _nonWaterfallRecipient) {
            revert InvalidTokenRecovery_InvalidRecipient();
        }

        uint256 amount;
        if (nonWaterfallToken == address(0)) {
            amount = address(this).balance;
            recipient.safeTransferETH(amount);
        } else {
            amount = ERC20(nonWaterfallToken).balanceOf(address(this));
            nonWaterfallToken.safeTransfer(recipient, amount);
        }

        emit RecoverNonWaterfallFunds(nonWaterfallToken, recipient, amount);
    }

    /// Withdraw an account's pulled balance
    /// @param account Address to withdraw on behalf of
    function withdraw(address account) external {
        uint256 amount = pullBalances[account];
        unchecked {
            // shouldn't underflow; fundsPendingWithdrawal = sum(pullBalances)
            fundsPendingWithdrawal -= uint128(amount);
        }
        pullBalances[account] = 0;

        address _token = token();
        if (_token == address(0)) {
            account.safeTransferETH(amount);
        } else {
            _token.safeTransfer(account, amount);
        }

        emit Withdrawal(account, amount);
    }

    /// -----------------------------------------------------------------------
    /// functions - view & pure
    /// -----------------------------------------------------------------------

    /// Return the waterfall recipients and their cumulative thresholds
    /// @return recipients Ordered recipients (the last is the residual recipient)
    /// @return thresholds Cumulative absolute thresholds (length = recipients.length - 1)
    function getTranches()
        public
        pure
        returns (address[] memory recipients, uint256[] memory thresholds)
    {
        uint256 numRecipients = numTranches();
        uint256 numThresholds;
        unchecked {
            // numRecipients >= 1 by construction
            numThresholds = numRecipients - 1;
        }
        uint256 thresholdsOffset = RECIPIENTS_OFFSET +
            numRecipients *
            ADDRESS_BYTES;

        recipients = new address[](numRecipients);
        thresholds = new uint256[](numThresholds);

        for (uint256 i; i < numRecipients; ) {
            recipients[i] = _getArgAddress(
                RECIPIENTS_OFFSET + i * ADDRESS_BYTES
            );
            unchecked {
                ++i;
            }
        }
        for (uint256 j; j < numThresholds; ) {
            thresholds[j] = _getArgUint256(thresholdsOffset + j * UINT256_BYTES);
            unchecked {
                ++j;
            }
        }
    }

    /// Return the pending pull balance of an account
    function getPullBalance(address account) external view returns (uint256) {
        return pullBalances[account];
    }

    /// -----------------------------------------------------------------------
    /// functions - private & internal
    /// -----------------------------------------------------------------------

    /// Core waterfall logic
    /// @param pullFlowFlag PUSH (0) or PULL (1)
    function _waterfallFunds(uint256 pullFlowFlag) internal {
        address _token = token();
        uint256 currentBalance = _token == address(0)
            ? address(this).balance
            : ERC20(_token).balanceOf(address(this));

        uint256 _startingDistributedFunds = uint256(distributedFunds);
        uint256 _endingDistributedFunds;
        unchecked {
            // funds already distributed, less those still escrowed, plus the
            // balance now held, computed in uint256 (cannot overflow in practice)
            _endingDistributedFunds =
                _startingDistributedFunds -
                uint256(fundsPendingWithdrawal) +
                currentBalance;
        }
        if (_endingDistributedFunds > type(uint128).max) {
            revert InvalidDistribution_TooLarge();
        }
        distributedFunds = uint128(_endingDistributedFunds);

        (address[] memory recipients, uint256[] memory thresholds) = getTranches();

        (
            address[] memory payoutAddresses,
            uint256[] memory payouts
        ) = _computePayouts(
                _startingDistributedFunds,
                _endingDistributedFunds,
                recipients,
                thresholds
            );

        if (pullFlowFlag == PULL) {
            _creditPulls(payoutAddresses, payouts);
        } else {
            _pushPayouts(_token, payoutAddresses, payouts);
        }

        emit WaterfallFunds(payoutAddresses, payouts, pullFlowFlag);
    }

    /// Compute the recipients and amounts covering the (start, end] range
    function _computePayouts(
        uint256 startingDistributedFunds,
        uint256 endingDistributedFunds,
        address[] memory recipients,
        uint256[] memory thresholds
    )
        internal
        pure
        returns (address[] memory payoutAddresses, uint256[] memory payouts)
    {
        uint256 tranchesLength = thresholds.length;

        // first tranche whose threshold is above the starting distributed funds
        uint256 startIndex;
        for (; startIndex < tranchesLength; ++startIndex) {
            if (thresholds[startIndex] > startingDistributedFunds) break;
        }

        // first tranche whose threshold is above the ending distributed funds
        uint256 endIndex = startIndex;
        for (; endIndex < tranchesLength; ++endIndex) {
            if (thresholds[endIndex] > endingDistributedFunds) break;
        }

        uint256 payoutsSize;
        unchecked {
            payoutsSize = endIndex - startIndex + 1;
        }
        payoutAddresses = new address[](payoutsSize);
        payouts = new uint256[](payoutsSize);

        if (payoutsSize == 1) {
            payoutAddresses[0] = recipients[startIndex];
            unchecked {
                payouts[0] = endingDistributedFunds - startingDistributedFunds;
            }
            return (payoutAddresses, payouts);
        }

        unchecked {
            // first (partially filled) tranche
            payoutAddresses[0] = recipients[startIndex];
            payouts[0] = thresholds[startIndex] - startingDistributedFunds;

            // fully filled middle tranches
            uint256 lastIdx = payoutsSize - 1;
            for (uint256 j = 1; j < lastIdx; ++j) {
                uint256 idx = startIndex + j;
                payoutAddresses[j] = recipients[idx];
                payouts[j] = thresholds[idx] - thresholds[idx - 1];
            }

            // last (partially filled or residual) tranche
            payoutAddresses[lastIdx] = recipients[endIndex];
            payouts[lastIdx] =
                endingDistributedFunds -
                thresholds[endIndex - 1];
        }
    }

    /// Credit payouts to pull balances and update escrow total
    function _creditPulls(
        address[] memory payoutAddresses,
        uint256[] memory payouts
    ) internal {
        uint256 total;
        uint256 length = payouts.length;
        for (uint256 i; i < length; ) {
            uint256 amount = payouts[i];
            unchecked {
                // bounded by distributedFunds <= uint128 max
                pullBalances[payoutAddresses[i]] += amount;
                total += amount;
                ++i;
            }
        }
        fundsPendingWithdrawal = uint128(uint256(fundsPendingWithdrawal) + total);
    }

    /// Push payouts directly to recipients
    function _pushPayouts(
        address _token,
        address[] memory payoutAddresses,
        uint256[] memory payouts
    ) internal {
        uint256 length = payouts.length;
        if (_token == address(0)) {
            for (uint256 i; i < length; ) {
                payoutAddresses[i].safeTransferETH(payouts[i]);
                unchecked {
                    ++i;
                }
            }
        } else {
            for (uint256 i; i < length; ) {
                _token.safeTransfer(payoutAddresses[i], payouts[i]);
                unchecked {
                    ++i;
                }
            }
        }
    }
}
