pragma solidity ^0.8.4;

abstract contract Oracle {
    // ──────────────────────────────── Errors ────────────────────────────────
    error CardinalityNotAllowed();
    error TimeRequestedTooOld();

    // ──────────────────────────────── Structs ────────────────────────────────
    struct Observation {
        uint128 timestamp;
        uint128 cumulativeWorth;
    }

    struct ObservationIndex {
        uint128 cardinality; // number of active observations
        uint128 lastIndex;   // index of the most recent observation
    }

    // ──────────────────────────────── Storage ────────────────────────────────
    mapping(uint => Observation[65536]) internal observations;
    mapping(uint => ObservationIndex) internal observationIndex;

    // ──────────────────────────────── Write ────────────────────────────────
    function write(uint protoId, uint128 price) internal virtual {
        ObservationIndex storage idx = observationIndex[protoId];
        Observation storage lastObs = observations[protoId][uint(idx.lastIndex)];
        uint128 blockTs = uint128(block.timestamp);

        // No-op if timestamp unchanged
        if (blockTs == lastObs.timestamp) {
            return;
        }

        // First observation initialization
        if (idx.cardinality == 0) {
            unchecked {
                idx.cardinality = 1;
                idx.lastIndex = 0;
            }
            uint128 timeDelta = blockTs; // lastObs.timestamp == 0
            uint128 cum = uint128(uint256(lastObs.cumulativeWorth) + uint256(timeDelta) * price);
            lastObs.timestamp = blockTs;
            lastObs.cumulativeWorth = cum;
            return;
        }

        // Advance index if we have a valid previous observation
        if (lastObs.timestamp > 1) {
            unchecked {
                uint128 newIndex = idx.lastIndex + 1;
                if (newIndex == idx.cardinality) {
                    Observation storage slotObs = observations[protoId][uint(newIndex)];
                    if (slotObs.timestamp == 0) {
                        newIndex = 0; // wrap around
                    } else {
                        // expand buffer usage
                        idx.cardinality = idx.cardinality + 1;
                        // newIndex stays as old cardinality (first free slot)
                    }
                }
                idx.lastIndex = newIndex;
            }
        }

        // Compute new cumulative worth
        uint128 timeDelta = blockTs - lastObs.timestamp;
        uint128 newCum = uint128(uint256(lastObs.cumulativeWorth) + uint256(timeDelta) * price);

        // Store new observation
        Observation storage newObs = observations[protoId][uint(idx.lastIndex)];
        newObs.timestamp = blockTs;
        newObs.cumulativeWorth = newCum;
    }

    // ──────────────────────────────── Grow ────────────────────────────────
    function grow(uint protoId, uint16 newCardinality) external virtual {
        ObservationIndex storage idx = observationIndex[protoId];
        uint128 cur = idx.cardinality;

        if (newCardinality <= cur) {
            return;
        }

        unchecked {
            for (uint16 i = uint16(cur); i < newCardinality; ++i) {
                observations[protoId][i].timestamp = 1; // mark as initialized
            }
        }
        // Note: cardinality itself is increased lazily in `write`.
    }

    // ──────────────────────────────── Observe ────────────────────────────────
    function observe(
        uint protoId,
        uint128[] calldata secondsAgos,
        uint128 curWorth
    ) internal view virtual returns (uint128[] memory cumulativePrices) {
        ObservationIndex memory idx = observationIndex[protoId];
        cumulativePrices = new uint128[](secondsAgos.length);
        for (uint256 i = 0; i < secondsAgos.length; ++i) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], idx, curWorth);
        }
    }

    // ──────────────────────────────── Observe Single ────────────────────────────────
    function observeSingle(
        uint protoId,
        uint128 secondsAgo,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view virtual returns (uint128) {
        uint128 blockTs = uint128(block.timestamp);

        // Current observation
        if (secondsAgo == 0) {
            Observation memory lastObs = observations[protoId][uint(lastIndex.lastIndex)];
            if (blockTs != lastObs.timestamp) {
                return transform(lastObs, blockTs, curWorth);
            } else {
                return lastObs.cumulativeWorth;
            }
        }

        // Past observation
        uint128 targetTimestamp = blockTs - secondsAgo;
        (Observation memory before, Observation memory after) = getSurroundingObservations(
            protoId,
            targetTimestamp,
            lastIndex,
            curWorth
        );

        if (targetTimestamp == before.timestamp) {
            return before.cumulativeWorth;
        }
        if (targetTimestamp == after.timestamp) {
            return after.cumulativeWorth;
        }

        // Linear interpolation
        uint128 timeDiff = after.timestamp - before.timestamp;
        if (timeDiff == 0) {
            // Should not happen, but avoid division by zero
            return before.cumulativeWorth;
        }
        uint128 cumDiff = after.cumulativeWorth - before.cumulativeWorth;
        uint128 elapsed = targetTimestamp - before.timestamp;

        uint128 interpolated = uint128(
            (uint256(cumDiff) * elapsed) / timeDiff
        );
        return before.cumulativeWorth + interpolated;
    }

    // ──────────────────────────────── Get Surrounding Observations ────────────────────────────────
    function getSurroundingObservations(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view virtual returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        Observation memory newest = observations[protoId][uint(lastIndex.lastIndex)];

        // Exact match with newest
        if (targetTimestamp == newest.timestamp) {
            beforeOrAt = newest;
            atOrAfter = newest;
            return (beforeOrAt, atOrAfter);
        }

        // Target newer than newest -> extrapolate
        if (targetTimestamp > newest.timestamp) {
            beforeOrAt = newest;
            atOrAfter = Observation({
                timestamp: targetTimestamp,
                cumulativeWorth: transform(newest, targetTimestamp, curWorth)
            });
            return (beforeOrAt, atOrAfter);
        }

        // Determine oldest observation
        uint128 cardinality = lastIndex.cardinality;
        require(cardinality > 0, "No observations"); // safeguard

        uint128 oldestIdx = (lastIndex.lastIndex + 1) % cardinality;
        Observation memory oldest = observations[protoId][uint(oldestIdx)];

        if (targetTimestamp < oldest.timestamp) {
            revert TimeRequestedTooOld();
        }

        // Binary search within the buffer
        (beforeOrAt, atOrAfter) = binarySearch(protoId, targetTimestamp, lastIndex);
        return (beforeOrAt, atOrAfter);
    }

    // ──────────────────────────────── Binary Search ────────────────────────────────
    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    ) internal view virtual returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        uint128 cardinality = lastIndex.cardinality;
        uint128 left = 0;
        uint128 right = cardinality - 1;

        while (true) {
            uint128 mid = (left + right) / 2;
            uint128 midIdx = (lastIndex.lastIndex + 1 + mid) % cardinality;
            Observation memory obsBefore = observations[protoId][uint(midIdx)];
            uint128 nextIdx = (midIdx + 1) % cardinality;
            Observation memory obsAfter = observations[protoId][uint(nextIdx)];

            if (targetTimestamp < obsBefore.timestamp) {
                // Move left side
                if (mid == 0) {
                    // Should not happen due to earlier checks
                    beforeOrAt = obsBefore;
                    atOrAfter = obsAfter;
                    return (beforeOrAt, atOrAfter);
                }
                right = mid - 1;
            } else if (targetTimestamp > obsAfter.timestamp) {
                left = mid + 1;
            } else {
                beforeOrAt = obsBefore;
                atOrAfter = obsAfter;
                return (beforeOrAt, atOrAfter);
            }
        }
    }

    // ──────────────────────────────── Transform ────────────────────────────────
    function transform(
        Observation memory lastObservation,
        uint128 targetTimestamp,
        uint128 curWorth
    ) internal pure virtual returns (uint128) {
        uint128 timeDelta = targetTimestamp - lastObservation.timestamp;
        return uint128(uint256(lastObservation.cumulativeWorth) + uint256(timeDelta) * curWorth);
    }
}
