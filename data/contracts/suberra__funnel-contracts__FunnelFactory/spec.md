1. Purpose of the Contract
The FunnelFactory is a deployment manager responsible for creating and tracking instances of the Funnel contract, which acts as a wrapper or interface for specific ERC-20 tokens. It ensures that each unique token address has exactly one associated Funnel instance by using deterministic deployment, allowing the address of the Funnel to be predicted based solely on the token address. This design facilitates composability and allows other contracts to interact with Funnel instances without needing to query the factory for the address every time.

2. State
The contract maintains two pieces of persistent state:
- A public state variable `funnelImplementation` which stores the address of the logic contract (the Funnel implementation) used as the blueprint for all deployed instances.
- A public mapping `deployments` that associates each token address with its corresponding deployed Funnel contract address. This mapping serves as the registry of all active Funnel instances.

3. Functions and Constructor

**Constructor**
- **Action:** Initializes the contract by setting the `funnelImplementation` state variable to the address provided in the argument `_funnelImplementation`.
- **Access:** Executed only once during contract deployment.
- **Reverts:** None.
- **State Changes:** Sets `funnelImplementation`.
- **Events:** None.
- **Returns:** None.

**deployFunnelForToken(address _tokenAddress)**
- **Action:** Deploys a new Funnel instance for the specified token if one does not already exist.
- **Access:** Public (anyone can call).
- **Reverts:**
    - Reverts with the custom error `FunnelAlreadyDeployed` if a Funnel has already been deployed for `_tokenAddress` (i.e., `deployments[_tokenAddress]` is not the zero address).
    - Reverts with the custom error `InvalidToken` if `_tokenAddress` does not contain any code (i.e., it is an Externally Owned Account or an empty address).
- **State Changes:**
    - Updates `deployments[_tokenAddress]` to the address of the newly deployed Funnel.
- **Events:**
    - Emits `DeployedFunnel` with two arguments: `_tokenAddress` (the token for which the funnel was deployed) and `_funnelAddress` (the address of the new Funnel contract).
- **Returns:** The address of the newly deployed Funnel contract.
- **Edge Cases:**
    - The deployment is deterministic. If the same token address is used, the resulting Funnel address will always be the same, provided the factory address and implementation address remain constant.
    - The function calls an internal helper `_deployFunnel` which performs the actual cloning and initialization.

**getFunnelForToken(address _tokenAddress)**
- **Action:** Retrieves the address of the Funnel contract associated with the given token address.
- **Access:** Public View (read-only, does not modify state).
- **Reverts:**
    - Reverts with the custom error `FunnelNotDeployed` if no Funnel has been deployed for `_tokenAddress` (i.e., `deployments[_tokenAddress]` is the zero address).
- **State Changes:** None.
- **Events:** None.
- **Returns:** The address of the Funnel contract associated with `_tokenAddress`.

**isFunnel(address _funnelAddress)**
- **Action:** Verifies whether a given address is a valid, deployed Funnel contract managed by this factory.
- **Access:** Public View (read-only).
- **Reverts:** None.
- **State Changes:** None.
- **Events:** None.
- **Returns:** A boolean value. Returns `true` if the address is a valid Funnel, `false` otherwise.
- **Edge Cases:**
    - Returns `false` immediately if `_funnelAddress` has no code (is not a contract).
    - Attempts to call the `baseToken()` function on the target address. If this call fails (e.g., the contract does not implement the expected interface), it returns `false`.
    - If the `baseToken()` call succeeds but returns the zero address, it returns `false`.
    - If the `baseToken()` call succeeds and returns a non-zero address, it checks if the provided `_funnelAddress` matches the address returned by `getFunnelForToken` for that base token. It returns `true` only if they match; otherwise, it returns `false`.

4. Math Details
- **Deterministic Address Calculation:** The address of the deployed Funnel is calculated using the `cloneDeterministic` method from the OpenZeppelin Clones library. The salt used for this calculation is the token address cast to a `bytes32` value. Specifically, the token address (a 20-byte value) is converted to a `uint256` and then to a `bytes32`. This ensures that the Funnel address is a pure function of the factory address, the implementation address, and the token address.
- **No Arithmetic Operations:** The contract does not perform any addition, subtraction, multiplication, or division. There are no fees, rounding operations, or decimal adjustments involved in the factory logic itself.
- **Overflow:** Since no arithmetic is performed, there are no overflow or underflow risks within this contract.

5. Interactions with Other Contracts
- **Funnel Implementation:** The factory interacts with the contract at `funnelImplementation` to create clones. It does not call functions on the implementation directly for business logic but uses it as the bytecode source for the `cloneDeterministic` operation.
- **Deployed Funnel Instances:** After cloning, the factory calls the `initialize(address _tokenAddress)` function on the newly created Funnel instance. This is a one-time setup call that sets the token address inside the Funnel contract.
- **External Token Contracts:** The factory checks if the provided `_tokenAddress` has code to ensure it is a contract. It does not call any functions on the token contract itself.
- **ERC5827 Proxy Interface:** The `isFunnel` function interacts with the target address by attempting to call `baseToken()` via the `IERC5827Proxy` interface. This is used to verify that the target contract is indeed a Funnel proxy and to retrieve the token it is associated with for cross-verification against the factory's registry.