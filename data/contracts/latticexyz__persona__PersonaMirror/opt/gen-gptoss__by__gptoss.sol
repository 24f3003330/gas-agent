pragma solidity ^0.8.10;

import {Base64} from "base64/base64.sol";
import {BaseRelayRecipient} from "gsn/BaseRelayRecipient.sol";

interface L2CrossDomainMessenger {
    function xDomainMessageSender() external view returns (address);
}

contract PersonaMirror is BaseRelayRecipient {
    // ------------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------------
    event BridgeNuke(uint256 indexed personaId, uint256 nonce);
    event BridgeChangeOwner(uint256 indexed personaId, address indexed from, address indexed to, uint256 nonce);
    event Impersonate(uint256 indexed personaId, address indexed user, address indexed consumer);
    event Deimpersonate(uint256 indexed personaId, address indexed user, address indexed consumer);
    event Authorize(uint256 indexed personaId, address indexed user, address indexed consumer, bytes4[] fnSignatures);
    event Deauthorize(uint256 indexed personaId, address indexed user, address indexed consumer);

    // ------------------------------------------------------------------------
    // Immutable & Public State
    // ------------------------------------------------------------------------
    L2CrossDomainMessenger public immutable ovmL2CrossDomainMessenger;
    address public immutable personaL1;
    address public personaOwner;

    // ------------------------------------------------------------------------
    // Enums & Structs
    // ------------------------------------------------------------------------
    enum PersonaPermission { DENY, CONSUMER_SPECIFIC, FUNCTION_SPECIFIC }

    struct PersonaAuthorization {
        bool isAuthorized;
        bytes4[] authorizedFns;
    }

    struct ActivePersona {
        uint256 nonce;
        uint256 personaId;
    }

    struct PersonaTransientData {
        // user => consumer => authorization
        mapping(address => mapping(address => PersonaAuthorization)) authorizations;
    }

    // ------------------------------------------------------------------------
    // Mappings
    // ------------------------------------------------------------------------
    mapping(uint256 => address) public ownerOf;
    mapping(address => mapping(address => ActivePersona)) public activePersona;

    // internal nonce per persona
    mapping(uint256 => uint256) private _nonce;

    // transient data per personaId and nonce
    mapping(uint256 => mapping(uint256 => PersonaTransientData)) private _transientData;

    // ------------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------------
    constructor(address personaL1Addr, address ovmL2CrossDomainMessengerAddr) {
        personaOwner = msg.sender;
        personaL1 = personaL1Addr;
        ovmL2CrossDomainMessenger = L2CrossDomainMessenger(ovmL2CrossDomainMessengerAddr);
    }

    // ------------------------------------------------------------------------
    // Modifiers
    // ------------------------------------------------------------------------
    modifier onlyContractOwner() {
        require(_msgSender() == personaOwner, "ONLY_CONTRACT_OWNER");
        _;
    }

    modifier onlyPersonaOwner(uint256 personaId) {
        require(_msgSender() == ownerOf[personaId], "ONLY_PERSONA_OWNER");
        _;
    }

    modifier onlyL1Persona() {
        // must be called via the L2 messenger
        require(msg.sender == address(ovmL2CrossDomainMessenger), "ONLY_L1_PERSONA");
        address sender = ovmL2CrossDomainMessenger.xDomainMessageSender();
        require(sender == personaL1, "ONLY_L1_PERSONA");
        _;
    }

    // ------------------------------------------------------------------------
    // GSN Overrides
    // ------------------------------------------------------------------------
    function versionRecipient() public pure override returns (string memory) {
        return "0.0.1";
    }

    // ------------------------------------------------------------------------
    // Public View Functions
    // ------------------------------------------------------------------------
    function getActivePersona(address user, address consumer) external view returns (uint256) {
        ActivePersona memory ap = activePersona[user][consumer];
        if (ap.personaId == 0) {
            return 0;
        }
        uint256 currentNonce = _nonce[ap.personaId];
        return (ap.nonce == currentNonce) ? ap.personaId : 0;
    }

    function isAuthorized(
        uint256 personaId,
        address user,
        address consumer,
        bytes4 fnSignature
    ) external view returns (bool) {
        // Owner always authorized
        if (ownerOf[personaId] == user) {
            return true;
        }

        PersonaAuthorization storage auth = _transientData[personaId][_nonce[personaId]]
            .authorizations[user][consumer];

        if (!auth.isAuthorized) {
            return false;
        }

        // Consumer specific (empty fn list)
        if (auth.authorizedFns.length == 0) {
            return true;
        }

        // Function specific
        for (uint256 i = 0; i < auth.authorizedFns.length; i++) {
            if (auth.authorizedFns[i] == fnSignature) {
                return true;
            }
        }
        return false;
    }

    // ------------------------------------------------------------------------
    // Owner Management
    // ------------------------------------------------------------------------
    function setTrustedForwarder(address trustedForwarderAddr) external onlyContractOwner {
        _setTrustedForwarder(trustedForwarderAddr);
    }

    function setOwner(address newContractOwner) external onlyContractOwner {
        require(newContractOwner != address(0), "ZERO_ADDR");
        personaOwner = newContractOwner;
    }

    // ------------------------------------------------------------------------
    // Impersonation Logic
    // ------------------------------------------------------------------------
    function impersonate(uint256 personaId, address consumer) external {
        address caller = _msgSender();

        bool authorized = false;
        if (ownerOf[personaId] == caller) {
            authorized = true;
        } else {
            PersonaAuthorization storage auth = _transientData[personaId][_nonce[personaId]]
                .authorizations[caller][consumer];
            authorized = auth.isAuthorized;
        }

        require(authorized, "NOT_AUTHORIZED");

        uint256 currentNonce = _nonce[personaId];
        activePersona[caller][consumer] = ActivePersona({nonce: currentNonce, personaId: personaId});

        emit Impersonate(personaId, caller, consumer);
    }

    function deimpersonate(address consumer) external {
        address caller = _msgSender();
        uint256 activeId = this.getActivePersona(caller, consumer);
        require(activeId != 0, "NO_ACTIVE_PERSONA");

        delete activePersona[caller][consumer];

        emit Deimpersonate(activeId, caller, consumer);
    }

    // ------------------------------------------------------------------------
    // Authorization Management
    // ------------------------------------------------------------------------
    function authorize(
        uint256 personaId,
        address user,
        address consumer,
        bytes4[] calldata fnSignatures
    ) external onlyPersonaOwner(personaId) {
        PersonaAuthorization storage auth = _transientData[personaId][_nonce[personaId]]
            .authorizations[user][consumer];
        auth.isAuthorized = true;
        auth.authorizedFns = fnSignatures;

        emit Authorize(personaId, user, consumer, fnSignatures);
    }

    function deauthorize(
        uint256 personaId,
        address user,
        address consumer
    ) external onlyPersonaOwner(personaId) {
        // Delete authorization
        delete _transientData[personaId][_nonce[personaId]].authorizations[user][consumer];

        // If the user currently has this persona active for the consumer, remove it
        ActivePersona memory ap = activePersona[user][consumer];
        if (ap.personaId == personaId) {
            delete activePersona[user][consumer];
        }

        emit Deauthorize(personaId, user, consumer);
    }

    // ------------------------------------------------------------------------
    // Bridge Functions (called from L1 via messenger)
    // ------------------------------------------------------------------------
    function bridgeNuke(uint256 personaId) external onlyL1Persona {
        unchecked {
            _nonce[personaId] += 1;
        }
        emit BridgeNuke(personaId, _nonce[personaId]);
    }

    function bridgeChangeOwner(address to, uint256 personaId) external onlyL1Persona {
        address from = ownerOf[personaId];
        ownerOf[personaId] = to;
        unchecked {
            _nonce[personaId] += 1;
        }
        emit BridgeChangeOwner(personaId, from, to, _nonce[personaId]);
    }
}
