1. Purpose of the Contract
The `WaterfallModuleFactory` is a factory contract designed to deploy instances of the `WaterfallModule` contract efficiently using minimal proxy clones. It allows users to create waterfall distribution modules for specific tokens (including native ETH) by providing a list of recipients and payment thresholds. The factory encapsulates the validation logic for the waterfall configuration and handles the initialization of the new module instances.

2. State
The contract maintains a single piece of persistent state:
- **Implementation Address**: An immutable address pointing to the canonical `WaterfallModule` implementation contract. This address is set once during construction and never changes. It is used as the source code for all subsequent clone deployments.

3. Functions

**Constructor**
- **Action**: Deploys a new instance of the `WaterfallModule` contract.
- **Caller**: The deployer of the `WaterfallModuleFactory` contract.
- **Revert Conditions**: None explicitly defined in the constructor logic, though standard deployment failures (e.g., out of gas, invalid opcode) may occur.
- **State Changes**: Stores the address of the newly deployed `WaterfallModule` instance into the immutable variable `wmImpl`.
- **Events**: None.
- **Return Values**: None.

**createWaterfallModule**
- **Action**: Validates the provided waterfall configuration, packs the data into a specific binary format, and deploys a new minimal proxy clone of the `WaterfallModule` implementation initialized with this data.
- **Caller**: Any external account or contract (public/external function).
- **Parameters**:
    - `token`: The address of the ERC20 token to be waterfalled. The zero address (`0x0`) is used to represent native ETH.
    - `nonWaterfallRecipient`: The address that will receive any tokens sent to the module that do not match the waterfall token.
    - `recipients`: An array of addresses representing the waterfall recipients.
    - `thresholds`: An array of unsigned integers representing the absolute payment thresholds for the waterfall.
- **Revert Conditions**:
    1.  **InvalidWaterfall__TooFewRecipients**: Reverts if the length of the `recipients` array is less than 2.
    2.  **InvalidWaterfall__RecipientsAndThresholdsLengthMismatch**: Reverts if the length of the `thresholds` array is not exactly one less than the length of the `recipients` array.
    3.  **InvalidWaterfall__ZeroThreshold**: Reverts if the first element of the `thresholds` array (`thresholds[0]`) is zero.
    4.  **InvalidWaterfall__ThresholdTooLarge(index)**: Reverts if any threshold value in the array is greater than the maximum value of a 96-bit unsigned integer ($2^{96} - 1$). The `index` parameter indicates the position of the invalid threshold (0-based).
    5.  **InvalidWaterfall__ThresholdsOutOfOrder(index)**: Reverts if the thresholds are not strictly increasing. Specifically, if `thresholds[i]` is less than or equal to `thresholds[i-1]` for any `i > 0`. The `index` parameter indicates the position of the out-of-order threshold.
- **State Changes**:
    - Deploys a new contract instance (a clone of `wmImpl`).
    - No state is stored in the factory itself regarding the created modules.
- **Events**:
    - **CreateWaterfallModule**: Emitted upon successful deployment.
        - `waterfallModule` (indexed): The address of the newly created `WaterfallModule` clone.
        - `token`: The token address passed as an argument.
        - `nonWaterfallRecipient`: The non-waterfall recipient address passed as an argument.
        - `recipients`: The full array of recipient addresses passed as an argument.
        - `thresholds`: The full array of threshold values passed as an argument.
- **Return Values**:
    - `wm`: The address of the newly created `WaterfallModule` clone, cast to the `WaterfallModule` type.
- **Edge Cases**:
    - The last recipient in the `recipients` array does not have a corresponding threshold in the `thresholds` array. This recipient is designated to receive all residual flows after all defined thresholds are met.
    - The `token` parameter can be the zero address to indicate ETH.

4. Math Details
- **Threshold Packing**: The contract packs each threshold and its corresponding recipient into a single 256-bit integer for storage in the clone's initialization data.
    - The threshold value is shifted left by 160 bits.
    - The recipient address (cast to a 160-bit integer) is bitwise OR-ed with the shifted threshold.
    - This creates a structure where the upper 96 bits contain the threshold and the lower 160 bits contain the recipient address.
- **Threshold Constraints**:
    - Thresholds must fit within 96 bits (max value $2^{96} - 1$).
    - Thresholds must be strictly monotonically increasing.
    - The first threshold must be greater than zero.
- **Rounding/Decimals**: No rounding or decimal handling is performed in the factory. The thresholds are treated as absolute integer values. The interpretation of these values (e.g., as wei or with specific decimals) is handled by the `WaterfallModule` implementation, not the factory.
- **Overflow/Underflow**:
    - The length check `thresholdsLength != recipientsLength - 1` is performed in an unchecked context, but it is safe because `recipientsLength` is guaranteed to be at least 2 by the prior check.
    - The loop increment `++i` is in an unchecked context, which is safe as the loop bounds are strictly controlled by the array lengths.
    - The bit-shifting operation `thresholds[i] << ADDRESS_BITS` assumes the threshold fits in 96 bits, which is enforced by the `InvalidWaterfall__ThresholdTooLarge` check.

5. Interactions with Other Contracts
- **WaterfallModule**:
    - The factory imports and depends on the `WaterfallModule` contract.
    - During construction, the factory deploys a new instance of `WaterfallModule` to serve as the implementation.
    - During `createWaterfallModule`, the factory uses the `LibClone` library to deploy a minimal proxy (clone) of the `WaterfallModule` implementation.
    - The clone is initialized with packed data containing the `token`, `nonWaterfallRecipient`, the number of recipients, and the packed array of (threshold, recipient) pairs.
- **LibClone**:
    - The factory uses the `LibClone` library from the `solady` package to perform the clone deployment. This library provides the `clone` function which creates an EIP-1167 minimal proxy pointing to the implementation address.