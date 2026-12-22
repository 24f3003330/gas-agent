1. Purpose of the Contract
This contract serves as a base class for creating upgradeable smart contracts that operate behind a proxy pattern. It provides a mechanism to execute initialization logic exactly once, replacing the standard constructor which is ignored by proxies. It also includes safeguards to prevent implementation contracts from being initialized directly, ensuring that only the proxy instance manages the initialization state.

2. State
The contract maintains two pieces of internal state:
- A version number indicating the current initialization level of the contract. This is stored as an unsigned 8-bit integer. A value of 0 indicates the contract is uninitialized. A value of 255 indicates the contract is permanently locked and cannot be initialized or reinitialized. Any value between 1 and 254 indicates the contract has been initialized to that specific version.
- A boolean flag indicating whether the contract is currently in the middle of an initialization process. This is used to distinguish between top-level initialization calls and nested calls made by parent contracts during the initialization sequence.

3. Functions, Modifiers, and Constructor

Constructor
- Action: Immediately locks the contract to prevent any future initialization.
- Caller: The EVM during contract deployment.
- Revert Conditions: None.
- State Changes: Sets the internal version number to 255.
- Events: Emits an `Initialized` event with the argument 255.
- Edge Cases: This ensures that if this contract is deployed as a standalone implementation (not behind a proxy), it cannot be initialized by an attacker.

Modifier: `initializer`
- Action: Protects a function so it can only be called once to perform the initial setup. It is equivalent to `reinitializer(1)`.
- Caller: Any function within the contract or inherited contracts.
- Revert Conditions:
  - Reverts with the string `'Initializable: contract is already initialized'` if:
    - The call is a top-level call (not nested) AND the current version number is 1 or greater.
    - The call is a top-level call AND the contract is not a proxy (i.e., `address(this)` is not a contract) AND the current version number is exactly 1. Note: This specific condition allows re-initialization to version 1 only if the contract is not a proxy and was previously initialized to version 1, which is a specific edge case for non-proxy contexts, but generally, if `_initialized >= 1` in a top-level call, it reverts. *Correction based on code logic*: The condition is `(isTopLevelCall && _initialized < 1) || (!Address.isContract(address(this)) && _initialized == 1)`.
      - If `isTopLevelCall` is true: It requires `_initialized < 1`. If `_initialized` is 1 or more, it reverts.
      - If `isTopLevelCall` is false (nested call): The first part of the OR is false. It then checks `!Address.isContract(address(this)) && _initialized == 1`. If the contract is a proxy, `Address.isContract` is true, so this part is false. If the contract is not a proxy, it requires `_initialized == 1`.
      - *Clarification*: In standard proxy usage, `isTopLevelCall` is true for the entry point. If `_initialized` is 0, it proceeds. If `_initialized` is >= 1, it reverts.
- State Changes:
  - Sets the internal version number to 1.
  - If the call is top-level, sets the internal initializing flag to `true` before execution and `false` after execution.
- Events:
  - If the call is top-level, emits an `Initialized` event with the argument 1 after execution completes.
- Return Values: None.
- Edge Cases: If called from a nested context (where `_initializing` is already true), it does not toggle the initializing flag again, nor does it emit the event. It only updates the version number if the revert conditions are not met.

Modifier: `reinitializer(uint8 version)`
- Action: Protects a function so it can be called to upgrade the initialization state to a specific higher version.
- Caller: Any function within the contract or inherited contracts.
- Revert Conditions:
  - Reverts with the string `'Initializable: contract is already initialized'` if:
    - The internal initializing flag is `true` (meaning it is called from within another initializer).
    - The current internal version number is greater than or equal to the provided `version` argument.
- State Changes:
  - Sets the internal version number to the provided `version`.
  - Sets the internal initializing flag to `true` before execution and `false` after execution.
- Events:
  - Emits an `Initialized` event with the argument equal to the provided `version` after execution completes.
- Return Values: None.
- Edge Cases: Versions can jump (e.g., from 1 to 3). The order of execution for multiple reinitializers is the responsibility of the developer.

Modifier: `onlyInitializing`
- Action: Protects a function so it can only be called while an initialization process is active.
- Caller: Any function within the contract or inherited contracts.
- Revert Conditions:
  - Reverts with the string `'Initializable: contract is not initializing'` if the internal initializing flag is `false`.
- State Changes: None.
- Events: None.
- Return Values: None.
- Edge Cases: This is typically used by internal helper functions (like `__ERC20_init`) to ensure they are only called during the execution of an `initializer` or `reinitializer` modifier.

Function: `_disableInitializers`
- Action: Permanently locks the contract, preventing any future initialization or reinitialization.
- Caller: Internal functions only.
- Revert Conditions:
  - Reverts with the string `'Initializable: contract is initializing'` if the internal initializing flag is `true`.
- State Changes:
  - If the current internal version number is less than 255, it sets the internal version number to 255.
- Events:
  - If the version number was changed (i.e., it was less than 255), emits an `Initialized` event with the argument 255.
- Return Values: None.
- Edge Cases: If the contract is already locked (version 255), this function does nothing and does not emit an event.

Event: `Initialized`
- Arguments: A single unsigned 8-bit integer representing the version number.

4. Math Details
- Version Numbering: The version number is an unsigned 8-bit integer, ranging from 0 to 255.
- Rounding/Overflow: No arithmetic operations are performed on the version number other than comparison and assignment. There is no risk of overflow in the version number itself within the logic provided, as it is capped at 255.
- Fees/Decimals: Not applicable.

5. Interactions with Other Contracts
- This contract imports `Address` from `../oz-common/Address.sol`.
- It uses the `Address.isContract(address)` function to determine if the current execution context is a proxy contract. This is used in the `initializer` modifier to handle edge cases where the contract might be deployed directly rather than behind a proxy.
- It is designed to be inherited by other contracts (e.g., ERC20Upgradeable). Those contracts will call internal initialization functions (often prefixed with `__`) which are protected by the `onlyInitializing` modifier.