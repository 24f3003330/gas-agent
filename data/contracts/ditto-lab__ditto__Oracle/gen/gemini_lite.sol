pragma solidity ^0.8.4;

abstract contract Oracle {
    error CardinalityNotAllowed();
    error TimeRequestedTooOld();
    
    struct Observation { uint128 timestamp; uint128 cumulativeWorth; }
    struct ObservationIndex { uint128 cardinality; uint128 lastIndex; }
    
    mapping(uint => Observation[65536]) internal observations;
    mapping(uint => ObservationIndex) internal observationIndex;

    function write(uint protoId, uint128 price) internal virtual {
        ObservationIndex memory index = observationIndex[protoId];
        Observation memory lastObservation = observations[protoId][index.lastIndex];

        uint128 blockTimestamp = uint128(block.timestamp);
        if (lastObservation.timestamp == blockTimestamp) {
            return;
        }

        if (index.cardinality == 0) {
            index.cardinality = 1;
        }

        if (lastObservation.timestamp > 1) {
            unchecked {
                index.lastIndex++;
                if (index.lastIndex == index.cardinality) {
                    if (observations[protoId][index.lastIndex].timestamp != 0) {
                        if (index.cardinality < 65535) {
                            index.cardinality++;
                        }
                    }
                    index.lastIndex = 0;
                }
            }
        }

        uint128 timeDelta;
        unchecked {
            timeDelta = blockTimestamp - lastObservation.timestamp;
        }

        Observation memory newObservation = Observation({
            timestamp: blockTimestamp,
            cumulativeWorth: lastObservation.timestamp == 0 
                ? 0 
                : lastObservation.cumulativeWorth + timeDelta * price
        });

        observations[protoId][index.lastIndex] = newObservation;
        observationIndex[protoId] = index;
    }

    function grow(uint protoId, uint16 newCardinality) external virtual {
        uint128 currentCardinality = observationIndex[protoId].cardinality;
        if (newCardinality <= currentCardinality) {
            return;
        }
        
        unchecked {
            for (uint16 i = uint16(currentCardinality); i < newCardinality; i++) {
                observations[protoId][i].timestamp = 1;
            }
        }
    }

    function observe(
        uint protoId,
        uint128[] calldata secondsAgos,
        uint128 curWorth
    ) internal view virtual returns (uint128[] memory cumulativePrices) {
        ObservationIndex memory index = observationIndex[protoId];
        cumulativePrices = new uint128[](secondsAgos.length);
        for (uint i = 0; i < secondsAgos.length; i++) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], index, curWorth);
        }
    }

    function observeSingle(
        uint protoId,
        uint128 secondsAgo,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view virtual returns (uint128 cumulativePrice) {
        if (secondsAgo == 0) {
            Observation memory lastObservation = observations[protoId][lastIndex.lastIndex];
            if (lastObservation.timestamp != uint128(block.timestamp)) {
                return transform(lastObservation, uint128(block.timestamp), curWorth);
            }
            return lastObservation.cumulativeWorth;
        }

        uint128 targetTimestamp;
        unchecked {
            targetTimestamp = uint128(block.timestamp) - secondsAgo;
        }

        (Observation memory beforeOrAt, Observation memory atOrAfter) = getSurroundingObservations(
            protoId,
            targetTimestamp,
            lastIndex,
            curWorth
        );

        if (beforeOrAt.timestamp == targetTimestamp) {
            return beforeOrAt.cumulativeWorth;
        }
        if (atOrAfter.timestamp == targetTimestamp) {
            return atOrAfter.cumulativeWorth;
        }

        unchecked {
            uint128 observationTimeDelta = atOrAfter.timestamp - beforeOrAt.timestamp;
            uint128 targetTimeDelta = targetTimestamp - beforeOrAt.timestamp;
            return beforeOrAt.cumulativeWorth +
                ((atOrAfter.cumulativeWorth - beforeOrAt.cumulativeWorth) * targetTimeDelta) /
                observationTimeDelta;
        }
    }

    function getSurroundingObservations(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view virtual returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        Observation memory newestObservation = observations[protoId][lastIndex.lastIndex];

        if (targetTimestamp == newestObservation.timestamp) {
            return (newestObservation, newestObservation);
        }

        if (targetTimestamp > newestObservation.timestamp) {
            return (newestObservation, Observation({
                timestamp: targetTimestamp,
                cumulativeWorth: transform(newestObservation, targetTimestamp, curWorth)
            }));
        }

        uint128 oldestIndex;
        unchecked {
            oldestIndex = (lastIndex.lastIndex + 1) % lastIndex.cardinality;
        }
        Observation memory oldestObservation = observations[protoId][oldestIndex];
        
        if (oldestObservation.timestamp == 0 || oldestObservation.timestamp == 1) {
            oldestObservation = observations[protoId][0];
        }

        if (targetTimestamp < oldestObservation.timestamp) {
            revert TimeRequestedTooOld();
        }

        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    ) internal view virtual returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        uint128 cardinality = lastIndex.cardinality;
        uint128 l = 0;
        uint128 r = cardinality - 1;
        uint128 latestIndex = lastIndex.lastIndex;

        // Adjust indices considering circular buffer where oldest is right after latestIndex
        while (l <= r) {
            uint128 i = (l + r) / 2;
            uint128 transformedIndex;
            unchecked {
                transformedIndex = (latestIndex + 1 + i) % cardinality;
            }
            beforeOrAt = observations[protoId][transformedIndex];
            
            uint128 nextIndex;
            unchecked {
                nextIndex = (transformedIndex + 1) % cardinality;
            }
            atOrAfter = observations[protoId][nextIndex];

            if (targetTimestamp >= beforeOrAt.timestamp && targetTimestamp <= atOrAfter.timestamp) {
                return (beforeOrAt, atOrAfter);
            }

            if (targetTimestamp < beforeOrAt.timestamp) {
                if (i == 0) break;
                unchecked {
                    r = i - 1;
                }
            } else {
                unchecked {
                    l = i + 1;
                }
            }
        }

        return (beforeOrAt, atOrAfter);
    }

    function transform(
        Observation memory lastObservation,
        uint128 targetTimestamp,
        uint128 curWorth
    ) internal pure virtual returns (uint128 cumulativeWorth) {
        unchecked {
            uint128 timeDelta = targetTimestamp - lastObservation.timestamp;
            cumulativeWorth = lastObservation.cumulativeWorth + timeDelta * curWorth;
        }
    }
}
