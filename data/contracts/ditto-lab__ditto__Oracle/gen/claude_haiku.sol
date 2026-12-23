pragma solidity ^0.8.4;

abstract contract Oracle {
    error CardinalityNotAllowed();
    error TimeRequestedTooOld();

    struct Observation { uint128 timestamp; uint128 cumulativeWorth; }
    struct ObservationIndex { uint128 cardinality; uint128 lastIndex; }

    mapping(uint => Observation[65536]) internal observations;
    mapping(uint => ObservationIndex) internal observationIndex;

    /// @dev Records a new price observation for `protoId`. No-op if already written in this block.
    function write(uint protoId, uint128 price) internal {
        ObservationIndex memory index = observationIndex[protoId];
        Observation memory last = observations[protoId][index.lastIndex];
        uint128 nowTs = uint128(block.timestamp);

        if (nowTs == last.timestamp) {
            return;
        }

        unchecked {
            if (index.cardinality == 0) {
                index.cardinality = 1;
            }

            if (last.timestamp > 1) {
                index.lastIndex++;
                if (index.lastIndex == index.cardinality) {
                    if (observations[protoId][index.lastIndex].timestamp == 0) {
                        // Slot never activated: wrap around to the start of the buffer.
                        index.lastIndex = 0;
                    } else {
                        // Slot activated via grow(): expand the active buffer.
                        index.cardinality++;
                    }
                }
            }

            uint128 timeDelta = nowTs - last.timestamp;
            observations[protoId][index.lastIndex] = Observation({
                timestamp: nowTs,
                cumulativeWorth: last.cumulativeWorth + timeDelta * price
            });
        }

        observationIndex[protoId] = index;
    }

    /// @dev Prepares storage slots so that future writes can expand the buffer up to `newCardinality`.
    function grow(uint protoId, uint16 newCardinality) external {
        uint256 current = observationIndex[protoId].cardinality;
        unchecked {
            for (uint256 i = current; i < newCardinality; ++i) {
                observations[protoId][i].timestamp = 1;
            }
        }
    }

    /// @dev Returns the cumulative worth at each of the requested `secondsAgos` offsets.
    function observe(
        uint protoId,
        uint128[] calldata secondsAgos,
        uint128 curWorth
    ) internal view returns (uint128[] memory cumulativePrices) {
        uint256 len = secondsAgos.length;
        cumulativePrices = new uint128[](len);
        ObservationIndex memory lastIndex = observationIndex[protoId];
        for (uint256 i = 0; i < len; i++) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], lastIndex, curWorth);
        }
    }

    /// @dev Returns the cumulative worth `secondsAgo` seconds before the current block time.
    function observeSingle(
        uint protoId,
        uint128 secondsAgo,
        ObservationIndex memory lastIndex,
        uint128 curWorth
    ) internal view returns (uint128 cumulativePrice) {
        uint128 nowTs = uint128(block.timestamp);

        if (secondsAgo == 0) {
            Observation memory latest = observations[protoId][lastIndex.lastIndex];
            if (latest.timestamp != nowTs) {
                return transform(latest, nowTs, curWorth);
            }
            return latest.cumulativeWorth;
        }

        if (secondsAgo > nowTs) revert TimeRequestedTooOld();
        uint128 targetTimestamp = nowTs - secondsAgo;

        (Observation memory beforeOrAt, Observation memory atOrAfter) =
            getSurroundingObservations(protoId, targetTimestamp, lastIndex, curWorth);

        if (targetTimestamp == beforeOrAt.timestamp) {
            return beforeOrAt.cumulativeWorth;
        }
        if (targetTimestamp == atOrAfter.timestamp) {
            return atOrAfter.cumulativeWorth;
        }

        // Linear interpolation (rounds down).
        return
            beforeOrAt.cumulativeWorth +
            ((atOrAfter.cumulativeWorth - beforeOrAt.cumulativeWorth) *
                (targetTimestamp - beforeOrAt.timestamp)) /
            (atOrAfter.timestamp - beforeOrAt.timestamp);
    }

    /// @dev Finds the observations bracketing `targetTimestamp`, using `curWorth` for any virtual future point.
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
            Observation memory virtualObs = Observation({
                timestamp: targetTimestamp,
                cumulativeWorth: transform(newest, targetTimestamp, curWorth)
            });
            return (newest, virtualObs);
        }

        uint256 card = lastIndex.cardinality;
        uint256 oldestIdx = card == 0 ? 0 : (uint256(lastIndex.lastIndex) + 1) % card;
        Observation memory oldest = observations[protoId][oldestIdx];

        if (targetTimestamp < oldest.timestamp) revert TimeRequestedTooOld();

        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    /// @dev Binary search over the circular buffer, treated as a linear range from oldest to newest.
    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        uint256 card = lastIndex.cardinality;

        if (card < 2) {
            Observation memory single = observations[protoId][lastIndex.lastIndex];
            return (single, single);
        }

        // Physical index of the oldest observation.
        uint256 start = (uint256(lastIndex.lastIndex) + 1) % card;

        // Logical range [0, card - 2]: we need logical j and j + 1 to both exist.
        // Invariant: logical 0 (oldest) has timestamp <= target, logical card-1 (newest) > target.
        uint256 l = 0;
        uint256 r = card - 2;
        uint256 best = 0;

        while (l <= r) {
            uint256 mid = (l + r) / 2;
            Observation memory candidate = observations[protoId][(start + mid) % card];
            if (candidate.timestamp <= targetTimestamp) {
                best = mid;
                l = mid + 1;
            } else {
                // Safe: mid cannot be 0 here because logical 0 satisfies timestamp <= target.
                r = mid - 1;
            }
        }

        beforeOrAt = observations[protoId][(start + best) % card];
        atOrAfter = observations[protoId][(start + best + 1) % card];
    }

    /// @dev Projects the cumulative worth from `lastObservation` to `targetTimestamp` at a constant `curWorth`.
    function transform(
        Observation memory lastObservation,
        uint128 targetTimestamp,
        uint128 curWorth
    ) internal pure returns (uint128 cumulativeWorth) {
        cumulativeWorth = lastObservation.cumulativeWorth + (targetTimestamp - lastObservation.timestamp) * curWorth;
    }
}
