// SPDX-License-Identifier: MIT
pragma solidity ^0.8.10;

import {Base64} from "base64/base64.sol";
import {BaseRelayRecipient} from "gsn/BaseRelayRecipient.sol";

/// @notice Minimal interface of the L2 cross-domain messenger.
interface L2CrossDomainMessenger {
    /// @notice Returns the L1 sender of the cross-domain message being relayed.
    function xDomainMessageSender() external view returns (address);
}

/// @title PersonaMirror
/// @notice L2 mirror of an L1 persona system. Lets users impersonate personas
/// when interacting with consumer contracts, with owner-managed authorizations.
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

    /// @dev Current nonce of each persona. Bumping it invalidates transient data.
    mapping(uint256 => uint256) private _nonce;
    /// @dev personaId => nonce => transient data.
    mapping(uint256 => mapping(uint256 => PersonaTransientData)) private _transientData;

    modifier onlyContractOwner() {
        _checkContractOwner();
        _;
    }

    modifier onlyPersonaOwner(uint256 personaId) {
        _checkPersonaOwner(personaId);
        _;
    }

    modifier onlyL1Persona() {
        _checkL1Persona();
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
        ActivePersona storage active = activePersona[user][consumer];
        uint256 activeId = active.personaId;
        if (active.nonce == _nonce[activeId]) {
            personaId = activeId;
        }
    }

    function isAuthorized(
        uint256 personaId,
        address user,
        address consumer,
        bytes4 fnSignature
    ) public view returns (bool) {
        if (user == ownerOf[personaId]) return true;

        PersonaAuthorization storage auth = _authorization(personaId, _nonce[personaId], user, consumer);
        if (!auth.isAuthorized) return false;

        // Copy once so that each packed storage slot is read only one time.
        bytes4[] memory fns = auth.authorizedFns;
        uint256 length = fns.length;
        // An empty list means the whole consumer is authorized.
        if (length == 0) return true;

        for (uint256 i; i < length; ) {
            if (fns[i] == fnSignature) return true;
            unchecked {
                ++i;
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
        address user = _msgSender();
        uint256 nonce = _nonce[personaId];
        require(
            user == ownerOf[personaId] || _authorization(personaId, nonce, user, consumer).isAuthorized,
            "NOT_AUTHORIZED"
        );

        activePersona[user][consumer] = ActivePersona({nonce: nonce, personaId: personaId});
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
        PersonaAuthorization storage auth = _authorization(personaId, _nonce[personaId], user, consumer);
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

        ActivePersona storage active = activePersona[user][consumer];
        if (active.personaId == personaId) {
            delete activePersona[user][consumer];
        }

        emit Deauthorize(personaId, user, consumer);
    }

    function bridgeNuke(uint256 personaId) public onlyL1Persona {
        emit BridgeNuke(personaId, ++_nonce[personaId]);
    }

    function bridgeChangeOwner(address to, uint256 personaId) public onlyL1Persona {
        address from = ownerOf[personaId];
        ownerOf[personaId] = to;
        emit BridgeChangeOwner(personaId, from, to, ++_nonce[personaId]);
    }

    function _checkContractOwner() private view {
        require(_msgSender() == personaOwner, "ONLY_CONTRACT_OWNER");
    }

    function _checkPersonaOwner(uint256 personaId) private view {
        require(_msgSender() == ownerOf[personaId], "ONLY_PERSONA_OWNER");
    }

    function _checkL1Persona() private view {
        // `msg.sender` is used deliberately: bridge messages are never relayed through GSN.
        require(
            msg.sender == address(ovmL2CrossDomainMessenger) &&
                ovmL2CrossDomainMessenger.xDomainMessageSender() == personaL1,
            "ONLY_L1_PERSONA"
        );
    }

    /// @dev Authorization record for the given persona nonce.
    function _authorization(
        uint256 personaId,
        uint256 nonce,
        address user,
        address consumer
    ) private view returns (PersonaAuthorization storage) {
        return _transientData[personaId][nonce].authorizations[user][consumer];
    }
}
