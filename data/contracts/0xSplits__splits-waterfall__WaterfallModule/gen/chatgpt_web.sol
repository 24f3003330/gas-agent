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

    uint128 public distributedFunds;
    uint128 public fundsPendingWithdrawal;

    mapping(address => uint256) internal pullBalances;

    constructor() {}

    function token() public pure returns (address) {
        return _getArgAddress(0);
    }

    function nonWaterfallRecipient() public pure returns (address) {
        return _getArgAddress(20);
    }

    function numTranches() internal pure returns (uint256) {
        return uint256(_getArgUint64(40));
    }

    /*
     * Assumed immutable argument layout:
     * [token:20][nonWaterfallRecipient:20][numTranches:8]
     * [recipient:20][absoluteThreshold:32] repeated N-1 times
     * [residualRecipient:20].
     *
     * The specification does not explicitly define the factory's
     * byte-level encoding or exact event array boundaries.
     * This implementation uses compact arrays of active recipients.
     * Compilation and compatibility with the existing factory and
     * project test suite have not been independently verified.
     */

    function getTranches()
        public
        pure
        returns (
            address[] memory recipients,
            uint256[] memory thresholds
        )
    {
        uint256 count = numTranches();

        recipients = new address[](count);
        thresholds = new uint256[](count - 1);

        uint256 offset = 48;

        for (uint256 i; i < count - 1; ) {
            recipients[i] = _getArgAddress(offset);
            thresholds[i] = _getArgUint256(offset + 20);

            unchecked {
                offset += 52;
                ++i;
            }
        }

        recipients[count - 1] = _getArgAddress(offset);
    }

    function waterfallFunds() external payable {
        _waterfallFunds(false);
    }

    function waterfallFundsPull() external payable {
        _waterfallFunds(true);
    }

    function _waterfallFunds(bool pullFlow) internal {
        address asset = token();

        uint256 startingDistributedFunds = distributedFunds;
        uint256 pending = fundsPendingWithdrawal;
        uint256 balance = _balanceOf(asset);

        uint256 previouslyTransferred;

        unchecked {
            previouslyTransferred = startingDistributedFunds - pending;
        }

        if (
            balance >
            uint256(type(uint128).max) - previouslyTransferred
        ) {
            revert InvalidDistribution_TooLarge();
        }

        uint256 endingDistributedFunds =
            previouslyTransferred + balance;

        uint256 amount = endingDistributedFunds -
            startingDistributedFunds;

        (
            address[] memory recipients,
            uint256[] memory payouts
        ) = _calculatePayouts(
            startingDistributedFunds,
            endingDistributedFunds
        );

        distributedFunds = uint128(endingDistributedFunds);

        uint256 length = recipients.length;

        if (pullFlow) {
            unchecked {
                fundsPendingWithdrawal = uint128(pending + amount);
            }

            for (uint256 i; i < length; ) {
                uint256 payout = payouts[i];

                if (payout != 0) {
                    unchecked {
                        pullBalances[recipients[i]] += payout;
                    }
                }

                unchecked {
                    ++i;
                }
            }
        } else {
            for (uint256 i; i < length; ) {
                uint256 payout = payouts[i];

                if (payout != 0) {
                    _transfer(asset, recipients[i], payout);
                }

                unchecked {
                    ++i;
                }
            }
        }

        emit WaterfallFunds(
            recipients,
            payouts,
            pullFlow ? 1 : 0
        );
    }

    function _calculatePayouts(
        uint256 startingDistributedFunds,
        uint256 endingDistributedFunds
    )
        internal
        pure
        returns (
            address[] memory recipients,
            uint256[] memory payouts
        )
    {
        uint256 count = numTranches();

        if (startingDistributedFunds == endingDistributedFunds) {
            return (new address[](0), new uint256[](0));
        }

        uint256 last;

        unchecked {
            last = count - 1;
        }

        uint256 first;

        while (first < last) {
            uint256 threshold = _getArgUint256(
                68 + first * 52
            );

            if (startingDistributedFunds < threshold) {
                break;
            }

            unchecked {
                ++first;
            }
        }

        uint256 end = first;

        while (end < last) {
            uint256 threshold = _getArgUint256(
                68 + end * 52
            );

            if (endingDistributedFunds <= threshold) {
                break;
            }

            unchecked {
                ++end;
            }
        }

        uint256 length;

        unchecked {
            length = end - first + 1;
        }

        recipients = new address[](length);
        payouts = new uint256[](length);

        uint256 cursor = startingDistributedFunds;
        uint256 offset = 48 + first * 52;

        for (uint256 i; i < length; ) {
            recipients[i] = _getArgAddress(offset);

            uint256 upperBound = endingDistributedFunds;

            if (first + i < last) {
                uint256 threshold = _getArgUint256(offset + 20);

                if (threshold < upperBound) {
                    upperBound = threshold;
                }
            }

            unchecked {
                payouts[i] = upperBound - cursor;
                cursor = upperBound;
                offset += 52;
                ++i;
            }
        }
    }

    function recoverNonWaterfallFunds(
        address nonWaterfallToken,
        address recipient
    ) external payable {
        if (nonWaterfallToken == token()) {
            revert InvalidTokenRecovery_WaterfallToken();
        }

        address recoveryRecipient = nonWaterfallRecipient();

        if (recoveryRecipient != address(0)) {
            if (recipient != recoveryRecipient) {
                revert InvalidTokenRecovery_InvalidRecipient();
            }
        } else {
            uint256 count = numTranches();
            uint256 offset = 48;
            bool authorized;

            for (uint256 i; i < count; ) {
                if (_getArgAddress(offset) == recipient) {
                    authorized = true;
                    break;
                }

                unchecked {
                    offset += 52;
                    ++i;
                }
            }

            if (!authorized) {
                revert InvalidTokenRecovery_InvalidRecipient();
            }
        }

        uint256 amount = _balanceOf(nonWaterfallToken);

        _transfer(nonWaterfallToken, recipient, amount);

        emit RecoverNonWaterfallFunds(
            nonWaterfallToken,
            recipient,
            amount
        );
    }

    function withdraw(address account) external {
        uint256 amount = pullBalances[account];

        unchecked {
            fundsPendingWithdrawal -= uint128(amount);
        }

        delete pullBalances[account];

        _transfer(token(), account, amount);

        emit Withdrawal(account, amount);
    }

    function getPullBalance(
        address account
    ) external view returns (uint256) {
        return pullBalances[account];
    }

    function _balanceOf(
        address asset
    ) internal view returns (uint256) {
        if (asset == address(0)) {
            return address(this).balance;
        }

        return ERC20(asset).balanceOf(address(this));
    }

    function _transfer(
        address asset,
        address recipient,
        uint256 amount
    ) internal {
        if (asset == address(0)) {
            recipient.safeTransferETH(amount);
        } else {
            asset.safeTransfer(recipient, amount);
        }
    }
}
