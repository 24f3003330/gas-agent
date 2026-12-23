pragma solidity ^0.8.4;
//SPDX-License-Identifier: MIT

abstract contract Oracle {
    error CardinalityNotAllowed();
    error TimeRequestedTooOld();

    struct Observation {
        uint128 timestamp;
        uint128 cumulativeWorth;
    }

    struct ObservationIndex {
        uint128 cardinality; // max 65535 = type(uint16).max
        uint128 lastIndex;
    }

    // Observation array is 1 greater than the limit.
    mapping(uint => Observation[65536]) internal observations;
    mapping(uint => ObservationIndex) internal observationIndex;

    // write current price (before a trade).
    // If cardinality is 0, it first sets it to 1.
    function write(uint protoId, uint128 price) internal {
        ObservationIndex memory index = observationIndex[protoId];
        Observation memory lastObservation = observations[protoId][index.lastIndex];
        uint128 timestamp = uint128(block.timestamp);
        if (timestamp == lastObservation.timestamp) return;

        if (index.cardinality == 0) index.cardinality = 1;
        unchecked {
            if (lastObservation.timestamp > 1) {
                uint128 nextIndex = index.lastIndex + 1;
                if (nextIndex == index.cardinality) {
                    // since the maximum length is 65535, array's last timestamp is always 0
                    if (observations[protoId][nextIndex].timestamp == 0) {
                        nextIndex = 0;
                    } else {
                        ++index.cardinality;
                    }
                }
                index.lastIndex = nextIndex;
            }

            uint128 timeDelta = timestamp - lastObservation.timestamp;
            observations[protoId][index.lastIndex] = Observation({
                timestamp: timestamp,
                cumulativeWorth: lastObservation.cumulativeWorth + (timeDelta * price)
            });
            observationIndex[protoId] = index;
        }
    }

    function grow(uint protoId, uint16 newCardinality) external {
        uint128 curCardinality = observationIndex[protoId].cardinality;

        unchecked {
            for (uint i = curCardinality; i < newCardinality; ++i) {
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
        if (secondsAgo == 0) {
            Observation memory lastObservation = observations[protoId][lastIndex.lastIndex];
            if (block.timestamp != lastObservation.timestamp) {
                return transform(lastObservation, uint128(block.timestamp), curWorth);
            }
            return lastObservation.cumulativeWorth;
        }

        uint128 targetTimestamp = uint128(block.timestamp) - secondsAgo;

        (Observation memory beforeOrAt, Observation memory atOrAfter) =
            getSurroundingObservations(protoId, targetTimestamp, lastIndex, curWorth);

        if (targetTimestamp == beforeOrAt.timestamp) {
            return beforeOrAt.cumulativeWorth;
        } else if (targetTimestamp == atOrAfter.timestamp) {
            return atOrAfter.cumulativeWorth;
        } else {
            uint128 observationTimeDelta = atOrAfter.timestamp - beforeOrAt.timestamp;
            uint128 targetDelta = targetTimestamp - beforeOrAt.timestamp;

            return beforeOrAt.cumulativeWorth +
                ((atOrAfter.cumulativeWorth - beforeOrAt.cumulativeWorth) * targetDelta / observationTimeDelta);
        }
    }

    function getSurroundingObservations(
        uint protoId, uint128 targetTimestamp, ObservationIndex memory lastIndex, uint128 curWorth
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        beforeOrAt = observations[protoId][lastIndex.lastIndex];

        if (targetTimestamp == beforeOrAt.timestamp) {
            return (beforeOrAt, atOrAfter);
        } else if (targetTimestamp > beforeOrAt.timestamp) {
            atOrAfter.timestamp = targetTimestamp;
            atOrAfter.cumulativeWorth = transform(beforeOrAt, targetTimestamp, curWorth);
            return (beforeOrAt, atOrAfter);
        }

        beforeOrAt = observations[protoId][addmod(lastIndex.lastIndex, 1, lastIndex.cardinality)];
        if (targetTimestamp < beforeOrAt.timestamp) revert TimeRequestedTooOld();

        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    function binarySearch(
        uint protoId, uint128 targetTimestamp, ObservationIndex memory lastIndex
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        uint l = (lastIndex.lastIndex + 1) % lastIndex.cardinality;
        uint r = l + lastIndex.cardinality - 1;
        uint i;

        while (true) {
            i = (l + r) >> 1;
            beforeOrAt = observations[protoId][i % lastIndex.cardinality];
            atOrAfter = observations[protoId][addmod(i, 1, lastIndex.cardinality)];

            if (targetTimestamp < beforeOrAt.timestamp) r = i - 1;
            else if (targetTimestamp > atOrAfter.timestamp) l = i + 1;
            else break;
        }
    }

    function transform(
        Observation memory lastObservation, uint128 targetTimestamp, uint128 curWorth
    ) internal pure returns (uint128 cumulativeWorth) {
        return lastObservation.cumulativeWorth +
            (targetTimestamp - lastObservation.timestamp) * curWorth;
    }
}
