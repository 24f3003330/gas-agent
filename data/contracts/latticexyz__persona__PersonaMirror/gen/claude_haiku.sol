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

    // personaId => current nonce
    mapping(uint256 => uint256) private _nonce;
    // personaId => nonce => transient authorization data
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
        require(_isFromL1Persona(), "ONLY_L1_PERSONA");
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
        ActivePersona memory ap = activePersona[user][consumer];
        if (ap.personaId != 0 && ap.nonce == _nonce[ap.personaId]) {
            return ap.personaId;
        }
        return 0;
    }

    function isAuthorized(
        uint256 personaId,
        address user,
        address consumer,
        bytes4 fnSignature
    ) public view returns (bool) {
        if (ownerOf[personaId] == user) {
            return true;
        }

        PersonaAuthorization storage auth =
            _transientData[personaId][_nonce[personaId]].authorizations[user][consumer];

        if (!auth.isAuthorized) {
            return false;
        }

        bytes4[] storage fns = auth.authorizedFns;
        if (fns.length == 0) {
            // CONSUMER_SPECIFIC
            return true;
        }

        // FUNCTION_SPECIFIC
        for (uint256 i = 0; i < fns.length; i++) {
            if (fns[i] == fnSignature) {
                return true;
            }
        }
        return false;
    }

    function setTrustedForwarder(address trustedForwarderAddr) public onlyContractOwner {
        trustedForwarder = trustedForwarderAddr;
    }

    function setOwner(address newContractOwner) public onlyContractOwner {
        require(newContractOwner != address(0), "ZERO_ADDR");
        personaOwner = newContractOwner;
    }

    function impersonate(uint256 personaId, address consumer) public {
        address user = _msgSender();
        require(
            ownerOf[personaId] == user ||
                _transientData[personaId][_nonce[personaId]].authorizations[user][consumer].isAuthorized,
            "NOT_AUTHORIZED"
        );

        activePersona[user][consumer] = ActivePersona({
            nonce: _nonce[personaId],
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
        PersonaAuthorization storage auth =
            _transientData[personaId][_nonce[personaId]].authorizations[user][consumer];

        auth.isAuthorized = true;
        auth.authorizedFns = fnSignatures;

        emit Authorize(personaId, user, consumer, fnSignatures);
    }

    function deauthorize(
        uint256 personaId,
        address user,
        address consumer
    ) public onlyPersonaOwner(personaId) {
        delete _transientData[personaId][_nonce[personaId]].authorizations[user][consumer];

        ActivePersona memory ap = activePersona[user][consumer];
        if (ap.personaId == personaId) {
            delete activePersona[user][consumer];
        }

        emit Deauthorize(personaId, user, consumer);
    }

    function bridgeNuke(uint256 personaId) public onlyL1Persona {
        _nonce[personaId] += 1;

        emit BridgeNuke(personaId, _nonce[personaId]);
    }

    function bridgeChangeOwner(address to, uint256 personaId) public onlyL1Persona {
        address from = ownerOf[personaId];
        ownerOf[personaId] = to;
        _nonce[personaId] += 1;

        emit BridgeChangeOwner(personaId, from, to, _nonce[personaId]);
    }

    function _isFromL1Persona() internal view returns (bool) {
        if (msg.sender != address(ovmL2CrossDomainMessenger)) {
            return false;
        }
        try ovmL2CrossDomainMessenger.xDomainMessageSender() returns (address sender) {
            return sender == personaL1;
        } catch {
            return false;
        }
    }
}
