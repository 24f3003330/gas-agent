pragma solidity ^0.8.10;

import {Base64} from "base64/base64.sol";
import {BaseRelayRecipient} from "gsn/BaseRelayRecipient.sol";

interface L2CrossDomainMessenger {
    function xDomainMessageSender() external view returns (address);
}

contract PersonaMirror is BaseRelayRecipient {
    event BridgeNuke(uint256 indexed personaId, uint256 nonce);
    event BridgeChangeOwner(
        uint256 indexed personaId,
        address indexed from,
        address indexed to,
        uint256 nonce
    );
    event Impersonate(
        uint256 indexed personaId,
        address indexed user,
        address indexed consumer
    );
    event Deimpersonate(
        uint256 indexed personaId,
        address indexed user,
        address indexed consumer
    );
    event Authorize(
        uint256 indexed personaId,
        address indexed user,
        address indexed consumer,
        bytes4[] fnSignatures
    );
    event Deauthorize(
        uint256 indexed personaId,
        address indexed user,
        address indexed consumer
    );

    L2CrossDomainMessenger public immutable ovmL2CrossDomainMessenger;
    address public immutable personaL1;
    address public personaOwner;

    enum PersonaPermission {
        DENY,
        CONSUMER_SPECIFIC,
        FUNCTION_SPECIFIC
    }

    struct PersonaAuthorization {
        bool isAuthorized;
        bytes4[] authorizedFns;
    }

    struct ActivePersona {
        uint256 nonce;
        uint256 personaId;
    }

    struct PersonaTransientData {
        mapping(address => mapping(address => PersonaAuthorization)) authorizations;
    }

    mapping(uint256 => address) public ownerOf;
    mapping(address => mapping(address => ActivePersona)) public activePersona;

    mapping(uint256 => uint256) private _nonce;
    mapping(uint256 => mapping(uint256 => PersonaTransientData)) private _transientData;

    modifier onlyContractOwner() {
        require(_msgSender() == personaOwner, "ONLY_CONTRACT_OWNER");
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
        ovmL2CrossDomainMessenger = L2CrossDomainMessenger(
            ovmL2CrossDomainMessengerAddr
        );
    }

    function versionRecipient() public pure override returns (string memory) {
        return "0.0.1";
    }

    function getActivePersona(
        address user,
        address consumer
    ) public view returns (uint256 personaId) {
        ActivePersona storage active = activePersona[user][consumer];
        uint256 activeId = active.personaId;
        return active.nonce == _nonce[activeId] ? activeId : 0;
    }

    function isAuthorized(
        uint256 personaId,
        address user,
        address consumer,
        bytes4 fnSignature
    ) public view returns (bool) {
        if (user == ownerOf[personaId]) return true;

        PersonaAuthorization storage authorization =
            _transientData[personaId][_nonce[personaId]]
                .authorizations[user][consumer];

        if (!authorization.isAuthorized) return false;

        uint256 length = authorization.authorizedFns.length;
        if (length == 0) return true;

        for (uint256 i; i < length; ) {
            if (authorization.authorizedFns[i] == fnSignature) return true;
            unchecked {
                ++i;
            }
        }
        return false;
    }

    function setTrustedForwarder(
        address trustedForwarderAddr
    ) public onlyContractOwner {
        _setTrustedForwarder(trustedForwarderAddr);
    }

    function setOwner(address newContractOwner) public onlyContractOwner {
        require(newContractOwner != address(0), "ZERO_ADDR");
        personaOwner = newContractOwner;
    }

    function impersonate(uint256 personaId, address consumer) public {
        address user = _msgSender();
        uint256 currentNonce = _nonce[personaId];
        require(
            user == ownerOf[personaId] ||
                _transientData[personaId][currentNonce]
                    .authorizations[user][consumer].isAuthorized,
            "NOT_AUTHORIZED"
        );

        activePersona[user][consumer] = ActivePersona({
            nonce: currentNonce,
            personaId: personaId
        });
        emit Impersonate(personaId, user, consumer);
    }

    function deimpersonate(address consumer) public {
        address user = _msgSender();
        uint256 personaId = getActivePersona(user, consumer);
        require(personaId != 0, "NO_ACTIVE_PERSONA");

        delete activePersona[user][consumer];
        emit Deimpersonate(personaId, user, consumer);
    }

    function authorize(
        uint256 personaId,
        address user,
        address consumer,
        bytes4[] memory fnSignatures
    ) public onlyPersonaOwner(personaId) {
        PersonaAuthorization storage authorization =
            _transientData[personaId][_nonce[personaId]]
                .authorizations[user][consumer];

        authorization.isAuthorized = true;
        delete authorization.authorizedFns;
        for (uint256 i; i < fnSignatures.length; ) {
            authorization.authorizedFns.push(fnSignatures[i]);
            unchecked {
                ++i;
            }
        }

        emit Authorize(personaId, user, consumer, fnSignatures);
    }

    function deauthorize(
        uint256 personaId,
        address user,
        address consumer
    ) public onlyPersonaOwner(personaId) {
        delete _transientData[personaId][_nonce[personaId]]
            .authorizations[user][consumer];

        if (getActivePersona(user, consumer) == personaId) {
            delete activePersona[user][consumer];
        }

        emit Deauthorize(personaId, user, consumer);
    }

    function bridgeNuke(uint256 personaId) public onlyL1Persona {
        uint256 newNonce = ++_nonce[personaId];
        emit BridgeNuke(personaId, newNonce);
    }

    function bridgeChangeOwner(
        address to,
        uint256 personaId
    ) public onlyL1Persona {
        address from = ownerOf[personaId];
        ownerOf[personaId] = to;
        uint256 newNonce = ++_nonce[personaId];

        emit BridgeChangeOwner(personaId, from, to, newNonce);
    }
}
