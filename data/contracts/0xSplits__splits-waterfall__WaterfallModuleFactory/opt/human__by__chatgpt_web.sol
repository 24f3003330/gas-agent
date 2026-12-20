// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.17;

import {WaterfallModule} from "./WaterfallModule.sol";
import {LibClone} from "solady/utils/LibClone.sol";

/// @title WaterfallModuleFactory
/// @author 0xSplits
/// @notice A factory contract for cheaply deploying WaterfallModules.
/// @dev This contract uses token = address(0) to refer to ETH.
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

    uint256 internal constant ADDRESS_BITS = 160;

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

        uint256 previousThreshold = thresholds[0];

        if (previousThreshold == 0) {
            revert InvalidWaterfall__ZeroThreshold();
        }

        if (previousThreshold > type(uint96).max) {
            revert InvalidWaterfall__ThresholdTooLarge(0);
        }

        // Cache the previous threshold to avoid repeated calldata reads.
        for (uint256 i = 1; i < thresholdsLength;) {
            uint256 threshold = thresholds[i];

            if (threshold > type(uint96).max) {
                revert InvalidWaterfall__ThresholdTooLarge(i);
            }

            if (previousThreshold >= threshold) {
                revert InvalidWaterfall__ThresholdsOutOfOrder(i);
            }

            previousThreshold = threshold;

            unchecked {
                ++i;
            }
        }

        // Allocate the final packed payload directly, avoiding an intermediate
        // uint256 array and its subsequent ABI encoding.
        bytes memory data;

        // Safe assembly: calldata array lengths have been validated above.
        // All memory writes remain within the allocated payload and padding.
        // Address masking preserves Solidity's uint160 conversion semantics.
        assembly ("memory-safe") {
            let size := add(48, shl(5, recipientsLength))

            data := mload(0x40)
            mstore(data, size)

            let ptr := add(data, 0x20)
            let addressMask := 0xffffffffffffffffffffffffffffffffffffffff

            // token: 20 bytes
            mstore(ptr, shl(96, token))

            // nonWaterfallRecipient: 20 bytes
            mstore(add(ptr, 20), shl(96, nonWaterfallRecipient))

            // recipientsLength: 8 bytes
            mstore(add(ptr, 40), shl(192, recipientsLength))

            let dst := add(ptr, 48)
            let recipientPtr := recipients.offset
            let thresholdPtr := thresholds.offset
            let thresholdEnd := add(
                thresholdPtr,
                shl(5, thresholdsLength)
            )

            for {

            } lt(thresholdPtr, thresholdEnd) {

            } {
                mstore(
                    dst,
                    or(
                        shl(160, calldataload(thresholdPtr)),
                        and(calldataload(recipientPtr), addressMask)
                    )
                )

                dst := add(dst, 32)
                recipientPtr := add(recipientPtr, 32)
                thresholdPtr := add(thresholdPtr, 32)
            }

            // The final recipient has no associated threshold.
            mstore(
                dst,
                and(calldataload(recipientPtr), addressMask)
            )

            // Clear the trailing 16-byte padding.
            let end := add(dst, 32)
            mstore(end, 0)

            // Advance the free-memory pointer to a word-aligned address.
            mstore(
                0x40,
                and(add(end, 31), not(31))
            )
        }

        wm = WaterfallModule(address(wmImpl).clone(data));

        emit CreateWaterfallModule(
            address(wm),
            token,
            nonWaterfallRecipient,
            recipients,
            thresholds
        );
    }

    // Verification note: compilation, gas benchmarks, and the project's
    // existing test suite have not been executed in this environment.
}
