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
        Observation[65536] storage arr = observations[protoId];
        Observation memory last = arr[index.lastIndex];

        uint128 ts = uint128(block.timestamp);
        if (last.timestamp == ts) return;

        if (index.cardinality == 0) index.cardinality = 1;

        unchecked {
            if (last.timestamp > 1) {
                index.lastIndex++;
                if (index.lastIndex == index.cardinality) {
                    if (arr[index.lastIndex].timestamp == 0) {
                        index.lastIndex = 0;
                    } else {
                        index.cardinality++;
                    }
                }
            }

            uint128 timeDelta = ts - last.timestamp;
            arr[index.lastIndex] = Observation({
                timestamp: ts,
                cumulativeWorth: last.cumulativeWorth + (timeDelta * price)
            });
        }

        observationIndex[protoId] = index;
    }

    function grow(uint protoId, uint16 newCardinality) external {
        uint256 current = observationIndex[protoId].cardinality;
        Observation[65536] storage arr = observations[protoId];
        unchecked {
            for (uint256 i = current; i < newCardinality; i++) {
                arr[i].timestamp = 1;
            }
        }
    }

    function observe(
        uint protoId,
        uint128[] calldata secondsAgos,
        uint128 curWorth
    ) internal view returns (uint128[] memory cumulativePrices) {
        ObservationIndex memory lastIndex = observationIndex[protoId];
        uint256 len = secondsAgos.length;
        cumulativePrices = new uint128[](len);
        for (uint256 i = 0; i < len; ) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], lastIndex, curWorth);
            unchecked {
                ++i;
            }
        }
    }

    function observeSingle(
        uint protoId,
        uint128 secondsAgo,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (uint128 cumulativePrice) {
        if (secondsAgo == 0) {
            Observation memory last = observations[protoId][lastIndex.lastIndex];
            if (last.timestamp != uint128(block.timestamp)) {
                return transform(last, uint128(block.timestamp), curWorth);
            }
            return last.cumulativeWorth;
        }

        uint128 targetTimestamp = uint128(block.timestamp) - secondsAgo;
        (Observation memory beforeOrAt, Observation memory atOrAfter) =
            getSurroundingObservations(protoId, targetTimestamp, lastIndex, curWorth);

        if (targetTimestamp == beforeOrAt.timestamp) {
            return beforeOrAt.cumulativeWorth;
        } else if (targetTimestamp == atOrAfter.timestamp) {
            return atOrAfter.cumulativeWorth;
        } else {
            uint256 delta = uint256(atOrAfter.cumulativeWorth) - uint256(beforeOrAt.cumulativeWorth);
            uint256 num = delta * uint256(targetTimestamp - beforeOrAt.timestamp);
            uint256 den = uint256(atOrAfter.timestamp - beforeOrAt.timestamp);
            return uint128(uint256(beforeOrAt.cumulativeWorth) + num / den);
        }
    }

    function getSurroundingObservations(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        Observation[65536] storage arr = observations[protoId];
        beforeOrAt = arr[lastIndex.lastIndex];

        if (beforeOrAt.timestamp == targetTimestamp) {
            return (beforeOrAt, beforeOrAt);
        }

        if (beforeOrAt.timestamp < targetTimestamp) {
            atOrAfter = Observation({
                timestamp: targetTimestamp,
                cumulativeWorth: transform(beforeOrAt, targetTimestamp, curWorth)
            });
            return (beforeOrAt, atOrAfter);
        }

        uint256 card = lastIndex.cardinality == 0 ? 1 : lastIndex.cardinality;
        beforeOrAt = arr[(uint256(lastIndex.lastIndex) + 1) % card];
        if (beforeOrAt.timestamp <= 1) {
            beforeOrAt = arr[0];
        }

        if (targetTimestamp < beforeOrAt.timestamp) revert TimeRequestedTooOld();

        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        Observation[65536] storage arr = observations[protoId];
        uint256 card = lastIndex.cardinality == 0 ? 1 : lastIndex.cardinality;
        uint256 l = (uint256(lastIndex.lastIndex) + 1) % card;
        uint256 r = l + card - 1;
        uint256 i;

        while (true) {
            i = (l + r) / 2;
            beforeOrAt = arr[i % card];

            if (beforeOrAt.timestamp <= 1) {
                l = i + 1;
                continue;
            }

            atOrAfter = arr[(i + 1) % card];

            bool targetAtOrAfter = beforeOrAt.timestamp <= targetTimestamp;

            if (targetAtOrAfter && targetTimestamp <= atOrAfter.timestamp) break;

            if (!targetAtOrAfter) {
                if (i == 0) revert TimeRequestedTooOld();
                r = i - 1;
            } else {
                l = i + 1;
            }
        }
    }

    function transform(
        Observation memory lastObservation,
        uint128 targetTimestamp,
        uint128 curWorth
    ) internal pure returns (uint128 cumulativeWorth) {
        unchecked {
            return lastObservation.cumulativeWorth + (targetTimestamp - lastObservation.timestamp) * curWorth;
        }
    }
}
