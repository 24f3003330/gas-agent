pragma solidity ^0.8.2;

import '../oz-common/Address.sol';

abstract contract Initializable {
    /**
     * @dev Emitted when the contract has been initialized or reinitialized.
     */
    event Initialized(uint8 version);

    // _initialized stores the current version of the contract. 
    // 0 means uninitialized, 255 means permanently locked.
    uint8 private _initialized;

    // _initializing indicates if the contract is currently under initialization
    bool private _initializing;

    constructor() {
        // Immediately lock the contract upon deployment to prevent direct initialization
        _initialized = 255;
        emit Initialized(255);
    }

    /**
     * @dev A modifier that defines a protected initializer function. Be aware that this may not cover
     * constructors in non-upgradeable contracts.
     */
    modifier initializer() {
        bool isTopLevelCall = !_initializing;
        
        // Revert conditions:
        // 1. If it's a top level call and _initialized >= 1 (unless not a contract and _initialized == 1 for non-proxy edge cases).
        // 2. If it's not a top level call and _initializing is true (handled implicitly by isTopLevelCall, but let's be precise).
        // Specifically matching OpenZeppelin's Initializable logic:
        bool canInitialize = (isTopLevelCall && _initialized < 1) || (!Address.isContract(address(this)) && _initialized == 1);
        
        require(canInitialize, "Initializable: contract is already initialized");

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
     * @dev A modifier that defines a protected re-initializer function.
     */
    modifier reinitializer(uint8 version) {
        require(!_initializing && _initialized < version, "Initializable: contract is already initialized");
        
        _initialized = version;
        _initializing = true;

        _;

        _initializing = false;
        emit Initialized(version);
    }

    /**
     * @dev Modifier to protect an initialization function so that it can only be called at the
     * time of initialization.
     */
    modifier onlyInitializing() {
        require(_initializing, "Initializable: contract is not initializing");
        _;
    }

    /**
     * @dev Locks the contract, preventing any future reinitialization.
     */
    function _disableInitializers() internal virtual {
        require(!_initializing, "Initializable: contract is initializing");

        uint8 initialized = _initialized;
        if (initialized < 255) {
            _initialized = 255;
            emit Initialized(255);
        }
    }
}
