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
        ObservationIndex storage indexSlot = observationIndex[protoId];
        uint128 cardinality = indexSlot.cardinality;
        uint128 lastIdx = indexSlot.lastIndex;
        Observation[65536] storage buf = observations[protoId];
        Observation memory last = buf[lastIdx];
        uint128 nowTs = uint128(block.timestamp);

        if (nowTs == last.timestamp) {
            return;
        }

        unchecked {
            if (cardinality == 0) {
                cardinality = 1;
            }

            if (last.timestamp > 1) {
                lastIdx++;
                if (lastIdx == cardinality) {
                    if (buf[lastIdx].timestamp == 0) {
                        // Slot never activated: wrap around to the start of the buffer.
                        lastIdx = 0;
                    } else {
                        // Slot activated via grow(): expand the active buffer.
                        cardinality++;
                    }
                }
            }

            uint128 timeDelta = nowTs - last.timestamp;
            buf[lastIdx] = Observation({
                timestamp: nowTs,
                cumulativeWorth: last.cumulativeWorth + timeDelta * price
            });
        }

        observationIndex[protoId] = ObservationIndex({cardinality: cardinality, lastIndex: lastIdx});
    }

    /// @dev Prepares storage slots so that future writes can expand the buffer up to `newCardinality`.
    function grow(uint protoId, uint16 newCardinality) external {
        uint256 current = observationIndex[protoId].cardinality;
        Observation[65536] storage buf = observations[protoId];
        unchecked {
            for (uint256 i = current; i < newCardinality; ++i) {
                buf[i].timestamp = 1;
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
        for (uint256 i = 0; i < len; ) {
            cumulativePrices[i] = observeSingle(protoId, secondsAgos[i], lastIndex, curWorth);
            unchecked {
                ++i;
            }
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
        // Safe: secondsAgo <= nowTs was checked above.
        uint128 targetTimestamp;
        unchecked {
            targetTimestamp = nowTs - secondsAgo;
        }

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
        Observation[65536] storage buf = observations[protoId];
        Observation memory newest = buf[lastIndex.lastIndex];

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

        if (targetTimestamp < buf[oldestIdx].timestamp) revert TimeRequestedTooOld();

        return binarySearch(protoId, targetTimestamp, lastIndex);
    }

    /// @dev Binary search over the circular buffer, treated as a linear range from oldest to newest.
    function binarySearch(
        uint protoId,
        uint128 targetTimestamp,
        ObservationIndex memory lastIndex
    ) internal view returns (Observation memory beforeOrAt, Observation memory atOrAfter) {
        Observation[65536] storage buf = observations[protoId];
        uint256 card = lastIndex.cardinality;

        if (card < 2) {
            Observation memory single = buf[lastIndex.lastIndex];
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
            if (buf[(start + mid) % card].timestamp <= targetTimestamp) {
                best = mid;
                l = mid + 1;
            } else {
                // Safe: mid cannot be 0 here because logical 0 satisfies timestamp <= target.
                r = mid - 1;
            }
        }

        uint256 bestIdx = (start + best) % card;
        beforeOrAt = buf[bestIdx];
        atOrAfter = buf[(bestIdx + 1) % card];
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
