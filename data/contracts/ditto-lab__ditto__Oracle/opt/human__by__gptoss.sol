pragma solidity ^0.8.4;
//SPDX-License-Identifier: MIT

abstract contract Oracle {
    error CardinalityNotAllowed();
    error TimeRequestedTooOld();

    struct Observation {
        uint128 timestamp;
        uint128 cumulativeWorth;
    }

    // packed to a single 32‑byte slot
    struct ObservationIndex {
        uint16 cardinality; // max 65535 = type(uint16).max
        uint16 lastIndex;
    }

    // Observation array is 1 greater than the limit.
    mapping(uint => Observation[65536]) internal observations;
    mapping(uint => ObservationIndex) internal observationIndex;

    // write current price (before a trade).
    // If cardinality is 0, it first sets it to 1.
    function write(uint protoId, uint128 price) internal {
        ObservationIndex memory index = observationIndex[protoId];
        Observation memory lastObservation = observations[protoId][index.lastIndex];

        if (block.timestamp == lastObservation.timestamp) return;

        if (index.cardinality == 0) index.cardinality = 1;

        unchecked {
            if (lastObservation.timestamp > 1) {
                // advance lastIndex, wrap if needed
                ++index.lastIndex;
                if (index.lastIndex == index.cardinality) {
                    // if the slot we would wrap to is empty (timestamp == 0) we reuse it,
                    // otherwise we grow the cardinality by one (still ≤ 65535)
                    if (observations[protoId][index.lastIndex].timestamp == 0) {
                        index.lastIndex = 0;
                    } else {
                        ++index.cardinality;
                    }
                }
            }

            uint128 timeDelta = uint128(block.timestamp) - lastObservation.timestamp;
            observations[protoId][index.lastIndex] = Observation({
                timestamp: uint128(block.timestamp),
                cumulativeWorth: lastObservation.cumulativeWorth + (timeDelta * price)
            });
            observationIndex[protoId] = index;
        }
    }

    function grow(uint protoId, uint16 newCardinality) external {
        uint16 curCardinality = observationIndex[protoId].cardinality;

        unchecked {
            for (uint16 i = curCardinality; i < newCardinality; ++i) {
                observations[protoId][i].timestamp = 1;
            }
        }
    }

    function observe(
        uint protoId,
        uint128[] calldata secondsAgos,
        uint128 curWorth
    ) internal view returns (uint128[] memory cumulativePrices) {
        cumulativePrices = new uint128[](secondsAgos.length);
        ObservationIndex memory index = observationIndex[protoId];
        for (uint i = 0; i < secondsAgos.length; ++i) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], index, curWorth);
        }
    }

    function observeSingle(
        uint protoId,
        uint128 secondsAgo,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (uint128 cumulativePrice) {
        uint128 blockTs = uint128(block.timestamp);

        if (secondsAgo == 0) {
            Observation memory lastObservation = observations[protoId][lastIndex.lastIndex];
            if (blockTs != lastObservation.timestamp) {
                return transform(lastObservation, blockTs, curWorth);
            }
            return lastObservation.cumulativeWorth;
        }

        uint128 targetTimestamp = blockTs - secondsAgo;

        (Observation memory beforeOrAt, Observation memory atOrAfter) =
            getSurroundingObservations(protoId, targetTimestamp, lastIndex, curWorth);

        if (targetTimestamp == beforeOrAt.timestamp) {
            return beforeOrAt.cumulativeWorth;
        } else if (targetTimestamp == atOrAfter.timestamp) {
            return atOrAfter.cumulativeWorth;
        } else {
            unchecked {
                uint128 observationTimeDelta = atOrAfter.timestamp - beforeOrAt.timestamp;
                uint128 targetDelta = targetTimestamp - beforeOrAt.timestamp;
                return
                    beforeOrAt.cumulativeWorth +
                    ((atOrAfter.cumulativeWorth - beforeOrAt.cumulativeWorth) *
                        targetDelta) /
                    observationTimeDelta;
            }
        }
    }

    function getSurroundingObservations(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        // newest observation
        beforeOrAt = observations[protoId][lastIndex.lastIndex];

        if (targetTimestamp == beforeOrAt.timestamp) {
            return (beforeOrAt, atOrAfter);
        } else if (targetTimestamp > beforeOrAt.timestamp) {
            atOrAfter.timestamp = targetTimestamp;
            atOrAfter.cumulativeWorth = transform(beforeOrAt, targetTimestamp, curWorth);
            return (beforeOrAt, atOrAfter);
        }

        // oldest observation (lastIndex + 1) modulo cardinality
        uint16 oldestIdx = lastIndex.lastIndex + 1;
        if (oldestIdx >= lastIndex.cardinality) oldestIdx -= lastIndex.cardinality;
        beforeOrAt = observations[protoId][oldestIdx];

        if (targetTimestamp < beforeOrAt.timestamp) revert TimeRequestedTooOld();

        // binary search in the rotated sorted array
        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    )
        internal
        view
        returns (Observation memory beforeOrAt, Observation memory atOrAfter)
    {
        uint256 cardinality = uint256(lastIndex.cardinality);
        uint256 l = (uint256(lastIndex.lastIndex) + 1) % cardinality; // oldest
        uint256 r = l + cardinality - 1; // newest (exclusive for target)

        while (true) {
            uint256 i = (l + r) >> 1;
            uint256 idx = i % cardinality;
            uint256 idxNext = (i + 1) % cardinality;

            beforeOrAt = observations[protoId][idx];
            atOrAfter = observations[protoId][idxNext];

            if (targetTimestamp < beforeOrAt.timestamp) {
                r = i - 1;
            } else if (targetTimestamp > atOrAfter.timestamp) {
                l = i + 1;
            } else {
                break;
            }
        }
    }

    function transform(
        Observation memory lastObservation,
        uint128 targetTimestamp,
        uint128 curWorth
    ) internal pure returns (uint128 cumulativeWorth) {
        unchecked {
            return
                lastObservation.cumulativeWorth +
                (targetTimestamp - lastObservation.timestamp) *
                curWorth;
        }
    }
}
