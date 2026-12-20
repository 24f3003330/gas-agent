// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import {WaterfallModule} from "./WaterfallModule.sol";
import {LibClone} from "solady/utils/LibClone.sol";

contract WaterfallModuleFactory {
    error InvalidWaterfall__TooFewRecipients();
    error InvalidWaterfall__RecipientsAndThresholdsLengthMismatch();
    error InvalidWaterfall__ZeroThreshold();
    error InvalidWaterfall__ThresholdTooLarge(uint256 index);
    error InvalidWaterfall__ThresholdsOutOfOrder(uint256 index);

    using LibClone for address;

    event CreateWaterfallModule(
        address indexed waterfallModule,
        address token,
        address nonWaterfallRecipient,
        address[] recipients,
        uint256[] thresholds
    );

    WaterfallModule public immutable wmImpl;

    constructor() {
        wmImpl = new WaterfallModule();
    }

    function createWaterfallModule(
        address token,
        address nonWaterfallRecipient,
        address[] calldata recipients,
        uint256[] calldata thresholds
    ) external returns (WaterfallModule wm) {
        uint256 recipientsLength = recipients.length;
        uint256 thresholdsLength = thresholds.length;

        if (recipientsLength < 2) {
            revert InvalidWaterfall__TooFewRecipients();
        }

        unchecked {
            if (thresholdsLength != recipientsLength - 1) {
                revert InvalidWaterfall__RecipientsAndThresholdsLengthMismatch();
            }
        }

        if (thresholds[0] == 0) {
            revert InvalidWaterfall__ZeroThreshold();
        }

        uint256[] memory packedRecipients = new uint256[](recipientsLength);
        uint256 previousThreshold;

        for (uint256 i; i < thresholdsLength; ) {
            uint256 threshold = thresholds[i];

            if (threshold > type(uint96).max) {
                revert InvalidWaterfall__ThresholdTooLarge(i);
            }

            if (threshold <= previousThreshold) {
                revert InvalidWaterfall__ThresholdsOutOfOrder(i);
            }

            packedRecipients[i] =
                (threshold << 160) |
                uint256(uint160(recipients[i]));

            previousThreshold = threshold;

            unchecked {
                ++i;
            }
        }

        packedRecipients[thresholdsLength] =
            uint256(uint160(recipients[thresholdsLength]));

        // Assumes the implementation expects packed addresses,
        // a uint256 recipient count, and 32-byte recipient entries.
        // The exact layout must match WaterfallModule's argument offsets.
        bytes memory data = abi.encodePacked(
            token,
            nonWaterfallRecipient,
            recipientsLength,
            packedRecipients
        );

        wm = WaterfallModule(
            payable(address(wmImpl).clone(data))
        );

        emit CreateWaterfallModule(
            address(wm),
            token,
            nonWaterfallRecipient,
            recipients,
            thresholds
        );
    }
}
