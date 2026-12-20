// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.17;

import {WaterfallModule} from "./WaterfallModule.sol";
import {LibClone} from "solady/utils/LibClone.sol";

/// @title WaterfallModuleFactory
/// @notice Factory that deploys minimal-proxy clones of a canonical
/// WaterfallModule implementation, initialized with immutable-args data.
contract WaterfallModuleFactory {
    /// -----------------------------------------------------------------------
    /// errors
    /// -----------------------------------------------------------------------

    /// Invalid number of recipients, must have at least 2
    error InvalidWaterfall__TooFewRecipients();

    /// Invalid recipients & thresholds lengths; recipients must have one more
    /// entry than thresholds
    error InvalidWaterfall__RecipientsAndThresholdsLengthMismatch();

    /// Thresholds must be positive
    error InvalidWaterfall__ZeroThreshold();

    /// Invalid threshold at `index`; must be < 2^96
    /// @param index Index of too-large threshold
    error InvalidWaterfall__ThresholdTooLarge(uint256 index);

    /// Invalid threshold at `index`; must be strictly increasing
    /// @param index Index of out-of-order threshold
    error InvalidWaterfall__ThresholdsOutOfOrder(uint256 index);

    /// -----------------------------------------------------------------------
    /// libraries
    /// -----------------------------------------------------------------------

    using LibClone for address;

    /// -----------------------------------------------------------------------
    /// events
    /// -----------------------------------------------------------------------

    /// Emitted after a new waterfall module is deployed
    /// @param waterfallModule Address of newly created WaterfallModule clone
    /// @param token Address of ERC20 to waterfall (0x0 used for ETH)
    /// @param nonWaterfallRecipient Address to recover non-waterfall tokens to
    /// @param recipients Addresses to waterfall payments to
    /// @param thresholds Absolute payment thresholds for waterfall recipients
    /// (last recipient has no threshold & receives all residual flows)
    event CreateWaterfallModule(
        address indexed waterfallModule,
        address token,
        address nonWaterfallRecipient,
        address[] recipients,
        uint256[] thresholds
    );

    /// -----------------------------------------------------------------------
    /// storage
    /// -----------------------------------------------------------------------

    uint256 internal constant ADDRESS_BITS = 160;

    /// WaterfallModule implementation address
    WaterfallModule public immutable wmImpl;

    /// -----------------------------------------------------------------------
    /// constructor
    /// -----------------------------------------------------------------------

    constructor() {
        wmImpl = new WaterfallModule();
    }

    /// -----------------------------------------------------------------------
    /// functions
    /// -----------------------------------------------------------------------

    /// -----------------------------------------------------------------------
    /// functions - public & external
    /// -----------------------------------------------------------------------

    /// Create a new WaterfallModule clone
    /// @param token Address of ERC20 to waterfall (0x0 used for ETH)
    /// @param nonWaterfallRecipient Address to recover non-waterfall tokens to
    /// @param recipients Addresses to waterfall payments to
    /// @param thresholds Absolute payment thresholds for waterfall recipients
    /// (last recipient has no threshold & receives all residual flows)
    /// @return wm Address of new WaterfallModule clone
    function createWaterfallModule(
        address token,
        address nonWaterfallRecipient,
        address[] calldata recipients,
        uint256[] calldata thresholds
    ) external returns (WaterfallModule wm) {
        uint256 recipientsLength = recipients.length;
        uint256 thresholdsLength = thresholds.length;

        // validate configuration
        {
            if (recipientsLength < 2) {
                revert InvalidWaterfall__TooFewRecipients();
            }

            unchecked {
                // safe: recipientsLength >= 2
                if (thresholdsLength != recipientsLength - 1) {
                    revert InvalidWaterfall__RecipientsAndThresholdsLengthMismatch();
                }
            }

            if (thresholds[0] == 0) {
                revert InvalidWaterfall__ZeroThreshold();
            }
            if (thresholds[0] > type(uint96).max) {
                revert InvalidWaterfall__ThresholdTooLarge(0);
            }

            unchecked {
                // safe: loop bounded by thresholdsLength
                for (uint256 i = 1; i < thresholdsLength; ++i) {
                    if (thresholds[i] > type(uint96).max) {
                        revert InvalidWaterfall__ThresholdTooLarge(i);
                    }
                    if (thresholds[i - 1] >= thresholds[i]) {
                        revert InvalidWaterfall__ThresholdsOutOfOrder(i);
                    }
                }
            }
        }

        // pack (threshold, recipient) pairs: upper 96 bits threshold,
        // lower 160 bits recipient; last recipient has no threshold
        uint256[] memory tranches = new uint256[](recipientsLength);
        unchecked {
            // safe: thresholds[i] fits in 96 bits (validated above)
            for (uint256 i = 0; i < thresholdsLength; ++i) {
                tranches[i] = (thresholds[i] << ADDRESS_BITS) | uint256(uint160(recipients[i]));
            }
            // safe: recipientsLength >= 2
            tranches[recipientsLength - 1] = uint256(uint160(recipients[recipientsLength - 1]));
        }

        bytes memory data = abi.encodePacked(token, nonWaterfallRecipient, recipientsLength, tranches);

        wm = WaterfallModule(address(wmImpl).clone(data));

        emit CreateWaterfallModule(address(wm), token, nonWaterfallRecipient, recipients, thresholds);
    }
}
