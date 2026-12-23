pragma solidity ^0.8.4;

abstract contract Oracle {
    error CardinalityNotAllowed();
    error TimeRequestedTooOld();

    struct Observation {
        uint128 timestamp;
        uint128 cumulativeWorth;
    }

    struct ObservationIndex {
        uint128 cardinality;
        uint128 lastIndex;
    }

    mapping(uint => Observation[65536]) internal observations;
    mapping(uint => ObservationIndex) internal observationIndex;

    function write(uint protoId, uint128 price) internal {
        ObservationIndex memory index = observationIndex[protoId];
        Observation memory lastObservation = observations[protoId][index.lastIndex];

        if (lastObservation.timestamp == block.timestamp) return;

        if (index.cardinality == 0) {
            index.cardinality = 1;
        }

        if (lastObservation.timestamp > 1) {
            unchecked {
                index.lastIndex++;
            }

            if (index.lastIndex == index.cardinality) {
                if (observations[protoId][index.lastIndex].timestamp == 0) {
                    index.lastIndex = 0;
                } else {
                    unchecked {
                        index.cardinality++;
                    }
                }
            }
        }

        uint128 timestamp = uint128(block.timestamp);
        uint128 timeDelta;
        unchecked {
            timeDelta = timestamp - lastObservation.timestamp;
            observations[protoId][index.lastIndex] = Observation({
                timestamp: timestamp,
                cumulativeWorth: lastObservation.cumulativeWorth + timeDelta * price
            });
        }

        observationIndex[protoId] = index;
    }

    function grow(uint protoId, uint16 newCardinality) external {
        uint128 cardinality = observationIndex[protoId].cardinality;
        for (uint128 i = cardinality; i < newCardinality; ) {
            observations[protoId][i].timestamp = 1;
            unchecked {
                i++;
            }
        }
    }

    function observe(
        uint protoId,
        uint128[] calldata secondsAgos,
        uint128 curWorth
    ) internal view returns (uint128[] memory cumulativePrices) {
        ObservationIndex memory lastIndex = observationIndex[protoId];
        cumulativePrices = new uint128[](secondsAgos.length);
        for (uint256 i = 0; i < secondsAgos.length; ) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], lastIndex, curWorth);
            unchecked {
                i++;
            }
        }
    }

    function observeSingle(
        uint protoId,
        uint128 secondsAgo,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (uint128 cumulativePrice) {
        Observation memory lastObservation = observations[protoId][lastIndex.lastIndex];

        if (secondsAgo == 0) {
            if (lastObservation.timestamp != block.timestamp) {
                return transform(lastObservation, uint128(block.timestamp), curWorth);
            }
            return lastObservation.cumulativeWorth;
        }

        uint128 targetTimestamp;
        unchecked {
            targetTimestamp = uint128(block.timestamp) - secondsAgo;
        }

        (Observation memory beforeOrAt, Observation memory atOrAfter) =
            getSurroundingObservations(protoId, targetTimestamp, lastIndex, curWorth);

        if (targetTimestamp == beforeOrAt.timestamp) return beforeOrAt.cumulativeWorth;
        if (targetTimestamp == atOrAfter.timestamp) return atOrAfter.cumulativeWorth;

        unchecked {
            return beforeOrAt.cumulativeWorth
                + (atOrAfter.cumulativeWorth - beforeOrAt.cumulativeWorth)
                    * (targetTimestamp - beforeOrAt.timestamp)
                    / (atOrAfter.timestamp - beforeOrAt.timestamp);
        }
    }

    function getSurroundingObservations(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        Observation memory newest = observations[protoId][lastIndex.lastIndex];

        if (targetTimestamp == newest.timestamp) {
            return (newest, newest);
        }

        if (targetTimestamp > newest.timestamp) {
            return (
                newest,
                Observation({
                    timestamp: targetTimestamp,
                    cumulativeWorth: transform(newest, targetTimestamp, curWorth)
                })
            );
        }

        uint128 oldestIndex;
        unchecked {
            oldestIndex = (lastIndex.lastIndex + 1) % lastIndex.cardinality;
        }
        Observation memory oldest = observations[protoId][oldestIndex];
        if (oldest.timestamp == 0) {
            oldest = observations[protoId][0];
        }

        if (targetTimestamp < oldest.timestamp) revert TimeRequestedTooOld();

        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        uint256 cardinality = lastIndex.cardinality;
        uint256 oldestIndex = (uint256(lastIndex.lastIndex) + 1) % cardinality;
        if (observations[protoId][oldestIndex].timestamp == 0) oldestIndex = 0;

        uint256 l = 0;
        uint256 r = cardinality - 1;

        while (l <= r) {
            uint256 i = l + (r - l) / 2;
            uint256 beforeIndex = (oldestIndex + i) % cardinality;
            uint256 afterIndex = (beforeIndex + 1) % cardinality;

            beforeOrAt = observations[protoId][beforeIndex];
            atOrAfter = observations[protoId][afterIndex];

            if (targetTimestamp < beforeOrAt.timestamp) {
                if (i == 0) break;
                r = i - 1;
            } else if (targetTimestamp > atOrAfter.timestamp) {
                l = i + 1;
            } else {
                return (beforeOrAt, atOrAfter);
            }
        }

        return (beforeOrAt, atOrAfter);
    }

    function transform(
        Observation memory lastObservation,
        uint128 targetTimestamp,
        uint128 curWorth
    ) internal pure returns (uint128 cumulativeWorth) {
        unchecked {
            return lastObservation.cumulativeWorth
                + (targetTimestamp - lastObservation.timestamp) * curWorth;
        }
    }
}
