// SPDX-License-Identifier: MIT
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

    // @dev Data in this struct is "grandfathered"
    // when nonce is incremented. This can either happen
    // through bridgeNuke() or bridgeChangeOwner()
    struct PersonaTransientData {
        // user => consumer => authorization
        mapping(address => mapping(address => PersonaAuthorization)) authorizations;
    }

    // persona ID => persona nonce
    mapping(uint256 => uint256) internal _nonce;

    // persona ID => persona nonce => persona data
    mapping(uint256 => mapping(uint256 => PersonaTransientData)) internal _personaTransientData;

    // persona ID => owner
    mapping(uint256 => address) public ownerOf;

    // user address => consumer contract => active persona
    mapping(address => mapping(address => ActivePersona)) public activePersona;

    constructor(address personaL1Addr, address ovmL2CrossDomainMessengerAddr) {
        personaOwner = msg.sender;
        personaL1 = personaL1Addr;
        ovmL2CrossDomainMessenger = L2CrossDomainMessenger(ovmL2CrossDomainMessengerAddr);
    }

    /*///////////////////////////////////////////////////////////////
                            ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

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

    function _checkContractOwner() private view {
        require(_msgSender() == personaOwner, "ONLY_CONTRACT_OWNER");
    }

    function _checkPersonaOwner(uint256 personaId) private view {
        require(_msgSender() == ownerOf[personaId], "ONLY_PERSONA_OWNER");
    }

    function _checkL1Persona() private view {
        require(
            // no need for GSN's _msgSender here as this will come from the cross domain contract
            msg.sender == address(ovmL2CrossDomainMessenger) &&
                ovmL2CrossDomainMessenger.xDomainMessageSender() == personaL1,
            "ONLY_L1_PERSONA"
        );
    }

    /*///////////////////////////////////////////////////////////////
                            GSN SUPPORT
    //////////////////////////////////////////////////////////////*/

    function versionRecipient() public pure override returns (string memory) {
        return "0.0.1";
    }

    /*///////////////////////////////////////////////////////////////
                                VIEW
    //////////////////////////////////////////////////////////////*/

    function _getAuthorization(
        uint256 personaId,
        address user,
        address consumer
    ) internal view returns (PersonaAuthorization storage) {
        return _personaTransientData[personaId][_nonce[personaId]].authorizations[user][consumer];
    }

    function getActivePersona(address user, address consumer) public view returns (uint256 personaId) {
        // if nonce of active person matches current nonce, return persona id
        // otherwise, then impersonation has expired -> return 0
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
        if (user == ownerOf[personaId]) {
            return true;
        }

        PersonaAuthorization storage auth = _getAuthorization(personaId, user, consumer);
        if (!auth.isAuthorized) {
            return false;
        }

        bytes4[] memory fns = auth.authorizedFns;
        uint256 length = fns.length;
        // no function restrictions means the whole consumer is authorized
        if (length == 0) {
            return true;
        }

        for (uint256 i; i < length; ) {
            if (fns[i] == fnSignature) return true;
            unchecked {
                ++i;
            }
        }

        return false;
    }

    /*///////////////////////////////////////////////////////////////
                                ADMIN
    //////////////////////////////////////////////////////////////*/

    function setTrustedForwarder(address trustedForwarderAddr) public onlyContractOwner {
        _setTrustedForwarder(trustedForwarderAddr);
    }

    function setOwner(address newContractOwner) public onlyContractOwner {
        require(newContractOwner != address(0), "ZERO_ADDR");
        personaOwner = newContractOwner;
    }

    /*///////////////////////////////////////////////////////////////
                                MUTATION
    //////////////////////////////////////////////////////////////*/

    function impersonate(uint256 personaId, address consumer) public {
        address sender = _msgSender();
        require(
            sender == ownerOf[personaId] || _getAuthorization(personaId, sender, consumer).isAuthorized,
            "NOT_AUTHORIZED"
        );
        activePersona[sender][consumer] = ActivePersona(_nonce[personaId], personaId);

        emit Impersonate(personaId, sender, consumer);
    }

    function deimpersonate(address consumer) public {
        address sender = _msgSender();
        ActivePersona storage active = activePersona[sender][consumer];
        uint256 personaId = active.personaId;
        require(personaId != 0 && active.nonce == _nonce[personaId], "NO_ACTIVE_PERSONA");

        emit Deimpersonate(personaId, sender, consumer);

        active.nonce = 0;
        active.personaId = 0;
    }

    function authorize(
        uint256 personaId,
        address user,
        address consumer,
        bytes4[] memory fnSignatures
    ) public onlyPersonaOwner(personaId) {
        PersonaAuthorization storage auth = _getAuthorization(personaId, user, consumer);
        auth.isAuthorized = true;
        auth.authorizedFns = fnSignatures;

        emit Authorize(personaId, user, consumer, fnSignatures);
    }

    function deauthorize(
        uint256 personaId,
        address user,
        address consumer
    ) public onlyPersonaOwner(personaId) {
        delete _personaTransientData[personaId][_nonce[personaId]].authorizations[user][consumer];

        // We want to force deimpersonate the user only if they
        // are currently impersonating as `personaId`
        ActivePersona storage active = activePersona[user][consumer];
        if (active.personaId == personaId) {
            active.nonce = 0;
            active.personaId = 0;
        }

        emit Deauthorize(personaId, user, consumer);
    }

    /*///////////////////////////////////////////////////////////////
                            BRIDGING
    //////////////////////////////////////////////////////////////*/

    function bridgeNuke(uint256 personaId) public onlyL1Persona {
        uint256 newNonce = _nonce[personaId] + 1;
        _nonce[personaId] = newNonce;

        emit BridgeNuke(personaId, newNonce);
    }

    function bridgeChangeOwner(address to, uint256 personaId) public onlyL1Persona {
        address from = ownerOf[personaId];
        ownerOf[personaId] = to;
        uint256 newNonce = _nonce[personaId] + 1;
        _nonce[personaId] = newNonce;

        emit BridgeChangeOwner(personaId, from, to, newNonce);
    }
}
