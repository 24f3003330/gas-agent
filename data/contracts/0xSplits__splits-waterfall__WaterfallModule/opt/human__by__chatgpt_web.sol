// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.17;

import {Clone} from "solady/utils/Clone.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

contract WaterfallModule is Clone {
    using SafeTransferLib for address;

    error InvalidTokenRecovery_WaterfallToken();
    error InvalidTokenRecovery_InvalidRecipient();
    error InvalidDistribution_TooLarge();

    event ReceiveETH(uint256 amount);

    event WaterfallFunds(
        address[] recipients,
        uint256[] payouts,
        uint256 pullFlowFlag
    );

    event RecoverNonWaterfallFunds(
        address nonWaterfallToken,
        address recipient,
        uint256 amount
    );

    event Withdrawal(address account, uint256 amount);

    address internal constant ETH_ADDRESS = address(0);

    uint256 internal constant PUSH = 0;
    uint256 internal constant PULL = 1;

    uint256 internal constant ONE_WORD = 32;
    uint256 internal constant THRESHOLD_BITS = 96;
    uint256 internal constant ADDRESS_BITS = 160;
    uint256 internal constant ADDRESS_BITMASK =
        uint256(~0 >> THRESHOLD_BITS);

    uint256 internal constant TOKEN_OFFSET = 0;
    uint256 internal constant NON_WATERFALL_RECIPIENT_OFFSET = 20;
    uint256 internal constant NUM_TRANCHES_OFFSET = 40;
    uint256 internal constant TRANCHES_OFFSET = 48;

    function token() public pure returns (address) {
        return _getArgAddress(TOKEN_OFFSET);
    }

    function nonWaterfallRecipient() public pure returns (address) {
        return _getArgAddress(NON_WATERFALL_RECIPIENT_OFFSET);
    }

    function numTranches() internal pure returns (uint256) {
        return uint256(_getArgUint64(NUM_TRANCHES_OFFSET));
    }

    function _getTranche(uint256 i) internal pure returns (uint256) {
        unchecked {
            return _getArgUint256(TRANCHES_OFFSET + i * ONE_WORD);
        }
    }

    uint128 public distributedFunds;
    uint128 public fundsPendingWithdrawal;

    mapping(address => uint256) internal pullBalances;

    constructor() {}

    function waterfallFunds() external payable {
        _waterfallFunds(PUSH);
    }

    function waterfallFundsPull() external payable {
        _waterfallFunds(PULL);
    }

    function recoverNonWaterfallFunds(
        address nonWaterfallToken,
        address recipient
    ) external payable {
        if (nonWaterfallToken == token()) {
            revert InvalidTokenRecovery_WaterfallToken();
        }

        address recoveryRecipient = nonWaterfallRecipient();

        if (recoveryRecipient == address(0)) {
            uint256 count = numTranches();

            // Preserve the original failure for malformed zero-tranche
            // immutable arguments.
            if (count == 0) {
                getTranches();
            }

            bool validRecipient;

            for (uint256 i; i < count;) {
                if (address(uint160(_getTranche(i))) == recipient) {
                    validRecipient = true;
                    break;
                }

                unchecked {
                    ++i;
                }
            }

            if (!validRecipient) {
                revert InvalidTokenRecovery_InvalidRecipient();
            }
        } else if (recipient != recoveryRecipient) {
            revert InvalidTokenRecovery_InvalidRecipient();
        }

        uint256 amount;

        if (nonWaterfallToken == ETH_ADDRESS) {
            amount = address(this).balance;
            recipient.safeTransferETH(amount);
        } else {
            amount = ERC20(nonWaterfallToken).balanceOf(address(this));
            nonWaterfallToken.safeTransfer(recipient, amount);
        }

        emit RecoverNonWaterfallFunds(
            nonWaterfallToken,
            recipient,
            amount
        );
    }

    function withdraw(address account) external {
        address _token = token();
        uint256 tokenAmount = pullBalances[account];

        unchecked {
            fundsPendingWithdrawal -= uint128(tokenAmount);
        }

        pullBalances[account] = 0;

        if (_token == ETH_ADDRESS) {
            account.safeTransferETH(tokenAmount);
        } else {
            _token.safeTransfer(account, tokenAmount);
        }

        emit Withdrawal(account, tokenAmount);
    }

    function getTranches()
        public
        pure
        returns (
            address[] memory recipients,
            uint256[] memory thresholds
        )
    {
        uint256 count = numTranches();
        uint256 thresholdCount;

        unchecked {
            thresholdCount = count - 1;
        }

        recipients = new address[](count);
        thresholds = new uint256[](thresholdCount);

        uint256 i;

        for (; i < thresholdCount;) {
            uint256 tranche = _getTranche(i);

            recipients[i] = address(uint160(tranche));
            thresholds[i] = tranche >> ADDRESS_BITS;

            unchecked {
                ++i;
            }
        }

        recipients[i] = address(uint160(_getTranche(i)));
    }

    function getPullBalance(
        address account
    ) external view returns (uint256) {
        return pullBalances[account];
    }

    function _getPayoutRange(
        uint256 startingFunds,
        uint256 endingFunds
    )
        private
        pure
        returns (uint256 first, uint256 last)
    {
        uint256 count = numTranches();

        if (count == 0) {
            getTranches();
        }

        unchecked {
            uint256 finalTranche = count - 1;

            for (; first < finalTranche; ++first) {
                if (
                    (_getTranche(first) >> ADDRESS_BITS) >
                    startingFunds
                ) {
                    break;
                }
            }

            last = first;

            for (; last < finalTranche; ++last) {
                if (
                    (_getTranche(last) >> ADDRESS_BITS) >=
                    endingFunds
                ) {
                    break;
                }
            }
        }
    }

    function _getPayouts(
        uint256 startingFunds,
        uint256 endingFunds
    )
        private
        pure
        returns (
            address[] memory payoutAddresses,
            uint256[] memory payouts
        )
    {
        (uint256 first, uint256 last) = _getPayoutRange(
            startingFunds,
            endingFunds
        );

        unchecked {
            uint256 lastIndex = last - first;
            uint256 length = lastIndex + 1;

            payoutAddresses = new address[](length);
            payouts = new uint256[](length);

            uint256 paidOut = startingFunds;
            uint256 i;

            for (; i < lastIndex; ++i) {
                uint256 tranche = _getTranche(first + i);
                uint256 threshold = tranche >> ADDRESS_BITS;

                payoutAddresses[i] = address(uint160(tranche));
                payouts[i] = threshold - paidOut;

                paidOut = threshold;
            }

            payoutAddresses[i] = address(
                uint160(_getTranche(last))
            );

            payouts[i] = endingFunds - paidOut;
        }
    }

    function _waterfallFunds(uint256 pullFlowFlag) internal {
        address _token = token();

        uint256 startingFunds = uint256(distributedFunds);
        uint256 pendingFunds = uint256(fundsPendingWithdrawal);
        uint256 endingFunds;

        unchecked {
            endingFunds = startingFunds - pendingFunds + (
                _token == ETH_ADDRESS
                    ? address(this).balance
                    : ERC20(_token).balanceOf(address(this))
            );
        }

        (
            address[] memory payoutAddresses,
            uint256[] memory payouts
        ) = _getPayouts(startingFunds, endingFunds);

        if (endingFunds > type(uint128).max) {
            revert InvalidDistribution_TooLarge();
        }

        distributedFunds = uint128(endingFunds);

        uint256 length = payouts.length;

        if (pullFlowFlag == PULL) {
            for (uint256 i; i < length;) {
                uint256 amount = payouts[i];

                pullBalances[payoutAddresses[i]] += amount;
                pendingFunds += amount;

                unchecked {
                    ++i;
                }
            }

            fundsPendingWithdrawal = uint128(pendingFunds);
        } else if (_token == ETH_ADDRESS) {
            for (uint256 i; i < length;) {
                payoutAddresses[i].safeTransferETH(payouts[i]);

                unchecked {
                    ++i;
                }
            }
        } else {
            for (uint256 i; i < length;) {
                _token.safeTransfer(
                    payoutAddresses[i],
                    payouts[i]
                );

                unchecked {
                    ++i;
                }
            }
        }

        emit WaterfallFunds(
            payoutAddresses,
            payouts,
            pullFlowFlag
        );
    }
}

// Optimization notes:
// - Reads packed immutable tranches directly during recipient validation.
// - Avoids allocating complete recipient and threshold arrays internally.
// - Allocates payout arrays only for the applicable tranche range.
// - Moves payout-mode and token-type branching outside payout loops.
// - Preserves checked pull-balance arithmetic and external call ordering.
// - Preserves the public interface and storage layout.
// - Uses no additional inline assembly.
//
// Verification limitation:
// Compilation, project tests, and gas benchmarks have not been run.
// Actual gas savings depend on compiler settings and tranche distribution.
// Separate payout loops may increase deployment bytecode size.
