// SPDX-License-Identifier: MIT
pragma solidity ^0.8.2;

import '../oz-common/Address.sol';

/**
 * @title Initializable
 * @notice Base contract for upgradeable contracts used behind a proxy. It replaces the constructor
 * with initializer functions that can each run only once per version.
 * @dev The constructor locks the deployed instance, so an implementation contract can never be
 * initialized directly. A proxy has its own storage and therefore starts at version 0.
 *
 * Version values:
 * - 0: uninitialized
 * - 1 to 254: initialized to that version
 * - 255: permanently locked
 */
abstract contract Initializable {
    /// @dev Current initialization version.
    uint8 private _initialized;

    /// @dev True while an initializer or reinitializer is executing.
    bool private _initializing;

    /// @notice Emitted when the contract is initialized, reinitialized or locked.
    event Initialized(uint8 version);

    /// @dev Locks the instance being deployed. Written inline so that overrides of
    /// {_disableInitializers} cannot change this behavior.
    constructor() {
        _initialized = type(uint8).max;
        emit Initialized(type(uint8).max);
    }

    /**
     * @dev Protects the initial setup function, equivalent to `reinitializer(1)`.
     * A call is allowed if it is top-level and the version is 0, or if `address(this)` has no code
     * (for example during construction) and the version is already 1.
     */
    modifier initializer() {
        bool isTopLevelCall = !_initializing;
        require(
            (isTopLevelCall && _initialized < 1) || (!Address.isContract(address(this)) && _initialized == 1),
            'Initializable: contract is already initialized'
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
     * @dev Protects a function that upgrades the initialization state to a higher `version`.
     * It cannot be nested inside another initializer or reinitializer.
     * @param version The version to initialize to. It must be greater than the current one.
     */
    modifier reinitializer(uint8 version) {
        require(!_initializing && _initialized < version, 'Initializable: contract is already initialized');
        _initialized = version;
        _initializing = true;
        _;
        _initializing = false;
        emit Initialized(version);
    }

    /// @dev Restricts a function to being called while initialization is in progress.
    modifier onlyInitializing() {
        require(_initializing, 'Initializable: contract is not initializing');
        _;
    }

    /**
     * @dev Permanently prevents any further initialization or reinitialization.
     * Does nothing if the contract is already locked.
     */
    function _disableInitializers() internal virtual {
        require(!_initializing, 'Initializable: contract is initializing');
        if (_initialized < type(uint8).max) {
            _initialized = type(uint8).max;
            emit Initialized(type(uint8).max);
        }
    }
}
