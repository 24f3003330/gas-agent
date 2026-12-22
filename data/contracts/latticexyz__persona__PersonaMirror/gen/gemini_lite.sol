pragma solidity ^0.8.10;

import {Base64} from "base64/base64.sol";
import {BaseRelayRecipient} from "gsn/BaseRelayRecipient.sol";

interface L2CrossDomainMessenger {
    function xDomainMessageSender() external view returns (address);
}

contract PersonaMirror is BaseRelayRecipient {
    event BridgeNuke(uint256 indexed personaId, uint256 nonce);
    event BridgeChangeOwner(uint256 indexed personaId, address indexed from, address indexed to, uint256 nonce);
    event Impersonate(uint256 indexed personaId, address indexed user, address indexed consumer);
    event Deimpersonate(uint256 indexed personaId, address indexed user, address indexed consumer);
    event Authorize(uint256 indexed personaId, address indexed user, address indexed consumer, bytes4[] fnSignatures);
    event Deauthorize(uint256 indexed personaId, address indexed user, address indexed consumer);

    L2CrossDomainMessenger public immutable ovmL2CrossDomainMessenger;
    address public immutable personaL1;
    address public personaOwner;

    enum PersonaPermission { DENY, CONSUMER_SPECIFIC, FUNCTION_SPECIFIC }
    struct PersonaAuthorization { bool isAuthorized; bytes4[] authorizedFns; }
    struct ActivePersona { uint256 nonce; uint256 personaId; }
    struct PersonaTransientData { mapping(address => mapping(address => PersonaAuthorization)) authorizations; }

    mapping(uint256 => address) public ownerOf;
    mapping(address => mapping(address => ActivePersona)) public activePersona;

    // Internal mapping for nonces: personaId => nonce
    mapping(uint256 => uint256) private _nonces;
    // Internal mapping for transient data: personaId => nonce => PersonaTransientData
    mapping(uint256 => mapping(uint256 => PersonaTransientData)) private _transientData;

    modifier onlyContractOwner() {
        require(msg.sender == personaOwner, "ONLY_CONTRACT_OWNER");
        _;
    }

    modifier onlyPersonaOwner(uint256 personaId) {
        require(_msgSender() == ownerOf[personaId], "ONLY_PERSONA_OWNER");
        _;
    }

    modifier onlyL1Persona() {
        require(
            msg.sender == address(ovmL2CrossDomainMessenger) &&
            ovmL2CrossDomainMessenger.xDomainMessageSender() == personaL1,
            "ONLY_L1_PERSONA"
        );
        _;
    }

    constructor(address personaL1Addr, address ovmL2CrossDomainMessengerAddr) {
        personaOwner = msg.sender;
        personaL1 = personaL1Addr;
        ovmL2CrossDomainMessenger = L2CrossDomainMessenger(ovmL2CrossDomainMessengerAddr);
    }

    function versionRecipient() public pure override returns (string memory) {
        return "0.0.1";
    }

    function getActivePersona(address user, address consumer) public view returns (uint256 personaId) {
        ActivePersona memory active = activePersona[user][consumer];
        if (active.personaId == 0) {
            return 0;
        }
        if (active.nonce == _nonces[active.personaId]) {
            return active.personaId;
        }
        return 0;
    }

    function isAuthorized(
        uint256 personaId,
        address user,
        address consumer,
        bytes4 fnSignature
    ) public view returns (bool) {
        if (user == ownerOf[personaId]) {
            return true;
        }

        uint256 currentNonce = _nonces[personaId];
        PersonaAuthorization memory auth = _transientData[personaId][currentNonce].authorizations[user][consumer];

        if (!auth.isAuthorized) {
            return false;
        }

        // If authorizedFns is empty, it's CONSUMER_SPECIFIC (authorized for all functions)
        if (auth.authorizedFns.length == 0) {
            return true;
        }

        // Otherwise, check FUNCTION_SPECIFIC
        for (uint256 i = 0; i < auth.authorizedFns.length; i++) {
            if (auth.authorizedFns[i] == fnSignature) {
                return true;
            }
        }

        return false;
    }

    function setTrustedForwarder(address trustedForwarderAddr) public onlyContractOwner {
        _setTrustedForwarder(trustedForwarderAddr);
    }

    function setOwner(address newContractOwner) public onlyContractOwner {
        require(newContractOwner != address(0), "ZERO_ADDR");
        personaOwner = newContractOwner;
    }

    function impersonate(uint256 personaId, address consumer) public {
        address sender = _msgSender();
        bool authorized = (sender == ownerOf[personaId]) || isAuthorized(personaId, sender, consumer, bytes4(0));
        require(authorized, "NOT_AUTHORIZED");

        uint256 currentNonce = _nonces[personaId];
        activePersona[sender][consumer] = ActivePersona({
            nonce: currentNonce,
            personaId: personaId
        });

        emit Impersonate(personaId, sender, consumer);
    }

    function deimpersonate(address consumer) public {
        address sender = _msgSender();
        uint256 personaId = getActivePersona(sender, consumer);
        require(personaId != 0, "NO_ACTIVE_PERSONA");

        delete activePersona[sender][consumer];

        emit Deimpersonate(personaId, sender, consumer);
    }

    function authorize(
        uint256 personaId,
        address user,
        address consumer,
        bytes4[] memory fnSignatures
    ) public onlyPersonaOwner(personaId) {
        uint256 currentNonce = _nonces[personaId];
        PersonaAuthorization storage auth = _transientData[personaId][currentNonce].authorizations[user][consumer];
        auth.isAuthorized = true;
        auth.authorizedFns = fnSignatures;

        emit Authorize(personaId, user, consumer, fnSignatures);
    }

    function deauthorize(
        uint256 personaId,
        address user,
        address consumer
    ) public onlyPersonaOwner(personaId) {
        uint256 currentNonce = _nonces[personaId];
        delete _transientData[personaId][currentNonce].authorizations[user][consumer];

        ActivePersona memory active = activePersona[user][consumer];
        if (active.personaId == personaId && active.nonce == currentNonce) {
            delete activePersona[user][consumer];
        }

        emit Deauthorize(personaId, user, consumer);
    }

    function bridgeNuke(uint256 personaId) public onlyL1Persona {
        _nonces[personaId]++;
        emit BridgeNuke(personaId, _nonces[personaId]);
    }

    function bridgeChangeOwner(address to, uint256 personaId) public onlyL1Persona {
        address from = ownerOf[personaId];
        ownerOf[personaId] = to;
        _nonces[personaId]++;
        emit BridgeChangeOwner(personaId, from, to, _nonces[personaId]);
    }
}
