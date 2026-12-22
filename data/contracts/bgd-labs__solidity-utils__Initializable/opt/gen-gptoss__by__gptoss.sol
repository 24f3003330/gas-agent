pragma solidity ^0.8.2;

import '../oz-common/Address.sol';

abstract contract Initializable {
    /**
     * @dev Emitted when the contract has been initialized or reinitialized.
     */
    event Initialized(uint8 version);

    // Internal state variables (packed into two slots – keep layout for upgrade safety)
    uint8 private _initialized;
    bool private _initializing;

    /**
     * @dev Locks the contract, preventing any future initialization.
     * This constructor is executed only when the implementation contract is
     * deployed directly (not via a proxy).
     */
    constructor() {
        _initialized = 255;
        emit Initialized(255);
    }

    /**
     * @dev Modifier to protect an initializer function that can be invoked only
     * once. Equivalent to `reinitializer(1)`.
     *
     * Requirements:
     *
     * - The contract must not be initialized to version `1` or higher, unless
     *   it is being called from a non‑contract context (i.e., the implementation
     *   contract itself) and the current version is exactly `1`.
     */
    modifier initializer() {
        bool isTopLevelCall = !_initializing;
        uint8 init = _initialized; // cache to save a storage read

        require(
            (isTopLevelCall && init < 1) ||
                (!Address.isContract(address(this)) && init == 1),
            "Initializable: contract is already initialized"
        );

        _initialized = 1;
        if (isTopLevelCall) {
            _initializing = true;
        }
        _;
        if (isTopLevelCall) {
            _initializing = false;
            emit Initialized(1);
        }
    }

    /**
     * @dev Modifier to protect a reinitializer function that can be invoked
     * at most once, and only if the contract hasn't been initialized to a
     * greater version before.
     *
     * Requirements:
     *
     * - The contract must not be initializing.
     * - The current version must be less than `version`.
     */
    modifier reinitializer(uint8 version) {
        require(!_initializing, "Initializable: contract is already initialized");
        uint8 init = _initialized; // cache to save a storage read
        require(init < version, "Initializable: contract is already initialized");

        _initialized = version;
        _initializing = true;
        _;
        _initializing = false;
        emit Initialized(version);
    }

    /**
     * @dev Modifier to protect functions that can only be invoked during
     * an initialization process.
     *
     * Requirements:
     *
     * - The contract must be initializing.
     */
    modifier onlyInitializing() {
        require(_initializing, "Initializable: contract is not initializing");
        _;
    }

    /**
     * @dev Locks the contract, preventing any future (re)initialization.
     *
     * Requirements:
     *
     * - The contract must not be initializing.
     */
    function _disableInitializers() internal virtual {
        require(!_initializing, "Initializable: contract is initializing");
        if (_initialized < 255) {
            _initialized = 255;
            emit Initialized(255);
        }
    }
}
