1. Purpose of the Contract
This abstract contract implements a time-weighted average price (TWAP) oracle mechanism that records price observations over time to calculate cumulative price values. It allows external contracts to query the cumulative price at any point in the past within a defined time window, enabling the calculation of average prices over specific durations. The system uses a circular buffer of fixed size to store historical data, ensuring constant storage costs regardless of the duration of the protocol's operation.

2. State Storage
The contract maintains two internal mappings keyed by a protocol identifier (`protoId`):
*   `observations`: A mapping from `uint` to an array of 65,536 `Observation` structs. Each `Observation` struct contains a `timestamp` (uint128) and a `cumulativeWorth` (uint128). The array is treated as a circular buffer where valid entries are determined by the cardinality.
*   `observationIndex`: A mapping from `uint` to an `ObservationIndex` struct. This struct contains `cardinality` (uint128, representing the number of active observations, max 65,535) and `lastIndex` (uint128, representing the index of the most recent observation in the circular buffer).

3. Functions, Modifiers, and Internal Logic

**Constructor**
*   There is no constructor defined in this abstract contract.

**Custom Errors**
*   `CardinalityNotAllowed()`: Defined but not used in the provided code snippet.
*   `TimeRequestedTooOld()`: Reverted when a query requests a timestamp older than the oldest available observation in the buffer.

**Internal Function: `write(uint protoId, uint128 price)`**
*   **Purpose:** Records a new price observation for the given protocol ID.
*   **Caller:** Internal only.
*   **Revert Conditions:** None explicitly, but relies on unchecked arithmetic.
*   **State Changes:**
    1.  Retrieves the current `ObservationIndex` and the last recorded `Observation` for `protoId`.
    2.  If the current block timestamp equals the timestamp of the last observation, the function returns immediately without state changes.
    3.  If the current `cardinality` is 0, it is set to 1.
    4.  If the last observation's timestamp is greater than 1 (indicating a valid previous observation exists):
        *   Increments `lastIndex`.
        *   If the new `lastIndex` equals `cardinality`:
            *   Checks if the slot at the new `lastIndex` has a timestamp of 0. If so, it wraps around by setting `lastIndex` to 0.
            *   If the slot at the new `lastIndex` has a non-zero timestamp, it increments `cardinality` (expanding the buffer usage).
    5.  Calculates `timeDelta` as the difference between the current block timestamp and the last observation's timestamp.
    6.  Updates the `Observation` at the current `lastIndex` with the current block timestamp and a new `cumulativeWorth` calculated as: `lastObservation.cumulativeWorth + (timeDelta * price)`.
    7.  Saves the updated `ObservationIndex` to storage.
*   **Events:** None.
*   **Return Values:** None.
*   **Edge Cases:** If `cardinality` is 0, the first write initializes the buffer. The logic assumes `price` is non-negative.

**External Function: `grow(uint protoId, uint16 newCardinality)`**
*   **Purpose:** Increases the capacity of the observation buffer for a specific protocol ID.
*   **Caller:** Any external account or contract.
*   **Revert Conditions:** None.
*   **State Changes:**
    1.  Retrieves the current `cardinality` for `protoId`.
    2.  Iterates from the current `cardinality` up to (but not including) `newCardinality`.
    3.  For each index in this range, sets the `timestamp` of the corresponding `Observation` in the `observations` array to 1. This marks these slots as "initialized" or "active" in the circular buffer logic, distinguishing them from empty slots (timestamp 0).
    4.  Note: This function does *not* update the `cardinality` field in `observationIndex`. It only prepares the storage slots. The actual `cardinality` increase happens implicitly in `write` when it encounters a non-zero timestamp in a slot that was previously considered part of the active buffer logic, or more accurately, the `write` function logic relies on the timestamp check to determine if it should wrap or expand. *Correction based on code analysis*: The `write` function increments `cardinality` only if `observations[protoId][index.lastIndex].timestamp != 0` when `lastIndex` hits the current `cardinality`. By setting timestamps to 1 in `grow`, it allows `write` to increment `cardinality` up to `newCardinality` as new observations are written.
*   **Events:** None.
*   **Return Values:** None.
*   **Edge Cases:** If `newCardinality` is less than or equal to the current `cardinality`, the loop does not execute, making it a no-op.

**Internal Function: `observe(uint protoId, uint128[] calldata secondsAgos, uint128 curWorth)`**
*   **Purpose:** Calculates the cumulative price for multiple past time points.
*   **Caller:** Internal only.
*   **Revert Conditions:** Propagates reverts from `observeSingle`.
*   **State Changes:** None (view function).
*   **Events:** None.
*   **Return Values:** An array of `uint128` values, where each element is the cumulative price at the specified `secondsAgo` offset.
*   **Logic:** Iterates through the `secondsAgos` array and calls `observeSingle` for each entry, passing the current `ObservationIndex` and `curWorth`.

**Internal Function: `observeSingle(uint protoId, uint128 secondsAgo, ObservationIndex memory lastIndex, uint128 curWorth)`**
*   **Purpose:** Calculates the cumulative price at a specific past timestamp.
*   **Caller:** Internal only.
*   **Revert Conditions:** Reverts with `TimeRequestedTooOld()` if the requested timestamp is older than the oldest observation.
*   **State Changes:** None (view function).
*   **Events:** None.
*   **Return Values:** A `uint128` representing the cumulative price at the target timestamp.
*   **Logic:**
    1.  If `secondsAgo` is 0:
        *   Retrieves the last observation.
        *   If the current block timestamp differs from the last observation's timestamp, it calculates the cumulative worth up to the current block time using `transform` with `curWorth`.
        *   If the timestamps match, it returns the stored `cumulativeWorth`.
    2.  If `secondsAgo` is greater than 0:
        *   Calculates `targetTimestamp` as `block.timestamp - secondsAgo`.
        *   Calls `getSurroundingObservations` to find the observations immediately before and after the target timestamp.
        *   If `targetTimestamp` matches the timestamp of the "before" observation, returns its `cumulativeWorth`.
        *   If `targetTimestamp` matches the timestamp of the "after" observation, returns its `cumulativeWorth`.
        *   Otherwise, performs linear interpolation between the two surrounding observations to estimate the cumulative worth at the exact target timestamp. The formula is: `before.cumulativeWorth + ((after.cumulativeWorth - before.cumulativeWorth) * (targetTimestamp - before.timestamp) / (after.timestamp - before.timestamp))`.

**Internal Function: `getSurroundingObservations(uint protoId, uint128 targetTimestamp, ObservationIndex memory lastIndex, uint128 curWorth)`**
*   **Purpose:** Identifies the two observations that bracket the target timestamp.
*   **Caller:** Internal only.
*   **Revert Conditions:** Reverts with `TimeRequestedTooOld()` if the target timestamp is older than the oldest observation in the buffer.
*   **State Changes:** None (view function).
*   **Events:** None.
*   **Return Values:** A tuple of two `Observation` structs: `beforeOrAt` and `atOrAfter`.
*   **Logic:**
    1.  Checks if the target timestamp is equal to the newest observation's timestamp. If so, returns the newest observation as both `beforeOrAt` and `atOrAfter` (though `atOrAfter` is uninitialized in this specific branch, the caller handles the equality check).
    2.  If the target timestamp is newer than the newest observation, it constructs a virtual `atOrAfter` observation using `transform` with the current `curWorth` and returns the newest observation as `beforeOrAt`.
    3.  Checks if the target timestamp is older than the oldest observation (found by wrapping around the circular buffer). If so, reverts with `TimeRequestedTooOld()`.
    4.  Otherwise, calls `binarySearch` to find the surrounding observations.

**Internal Function: `binarySearch(uint protoId, uint128 targetTimestamp, ObservationIndex memory lastIndex)`**
*   **Purpose:** Performs a binary search on the circular buffer to find the observations surrounding the target timestamp.
*   **Caller:** Internal only.
*   **Revert Conditions:** None.
*   **State Changes:** None (view function).
*   **Events:** None.
*   **Return Values:** A tuple of two `Observation` structs: `beforeOrAt` and `atOrAfter`.
*   **Logic:**
    1.  Initializes `l` to the index of the oldest observation and `r` to the index of the newest observation, treating the circular buffer as a linear range of length `cardinality`.
    2.  Enters a loop that continues until the target timestamp is found between `beforeOrAt` and `atOrAfter`.
    3.  Calculates the midpoint `i`.
    4.  Maps `i` to the actual array index using modulo `cardinality`.
    5.  Retrieves the observation at the midpoint (`beforeOrAt`) and the next observation in the circular sequence (`atOrAfter`).
    6.  If the target timestamp is less than `beforeOrAt.timestamp`, moves the right boundary `r` to `i - 1`.
    7.  If the target timestamp is greater than `atOrAfter.timestamp`, moves the left boundary `l` to `i + 1`.
    8.  If the target timestamp is between `beforeOrAt.timestamp` and `atOrAfter.timestamp`, breaks the loop and returns these two observations.

**Internal Function: `transform(Observation memory lastObservation, uint128 targetTimestamp, uint128 curWorth)`**
*   **Purpose:** Calculates the cumulative worth at a future timestamp based on the last known observation and a constant price.
*   **Caller:** Internal only.
*   **Revert Conditions:** None.
*   **State Changes:** None (pure function).
*   **Events:** None.
*   **Return Values:** A `uint128` representing the estimated cumulative worth.
*   **Logic:** Returns `lastObservation.cumulativeWorth + (targetTimestamp - lastObservation.timestamp) * curWorth`.

4. Math Details
*   **Rounding:** The interpolation in `observeSingle` uses integer division, which truncates the result towards zero. This means the calculated cumulative price is rounded down.
*   **Overflow:** The contract uses `unchecked` blocks in `write` and `grow` to avoid overflow checks, assuming that `cumulativeWorth` and `timestamp` values will not exceed `uint128` limits. The `price` and `curWorth` parameters are `uint128`, and `timeDelta` is `uint128`. The product `timeDelta * price` is performed in `uint128` context within the unchecked block, so it will wrap around if it exceeds `2^128 - 1`.
*   **Decimals:** The contract does not specify a fixed number of decimals for prices or cumulative worth. The interpretation of the units (e.g., 18 decimals) is left to the caller. The `price` and `curWorth` parameters are raw `uint128` values.
*   **Fees:** No fees are calculated or deducted within this contract.

5. Interactions with Other Contracts
*   This is an abstract contract, so it does not directly interact with other contracts via external calls.
*   It is designed to be inherited by concrete contracts that will implement the `write` function calls (typically during trades) and expose the `observe` functionality to external consumers.
*   The `protoId` parameter allows a single instance of the inheriting contract to manage multiple independent price feeds, each with its own observation buffer.
*   The `curWorth` parameter passed to `observe` and `observeSingle` represents the current value of the asset or protocol, which is used to extrapolate the cumulative worth from the last recorded observation to the current block time. This value is expected to be provided by the caller, likely derived from the current market price or protocol state.