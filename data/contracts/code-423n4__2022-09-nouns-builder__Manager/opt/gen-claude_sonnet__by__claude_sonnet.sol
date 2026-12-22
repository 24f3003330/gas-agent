// SPDX-License-Identifier: MIT
pragma solidity 0.8.15;

import { UUPS } from "../lib/proxy/UUPS.sol";
import { Ownable } from "../lib/utils/Ownable.sol";
import { ERC1967Proxy } from "../lib/proxy/ERC1967Proxy.sol";
import { ManagerStorageV1 } from "./storage/ManagerStorageV1.sol";
import { IManager } from "./IManager.sol";
import { IToken } from "../token/IToken.sol";
import { IBaseMetadata } from "../token/metadata/interfaces/IBaseMetadata.sol";
import { IAuction } from "../auction/IAuction.sol";
import { ITreasury } from "../governance/treasury/ITreasury.sol";
import { IGovernor } from "../governance/governor/IGovernor.sol";

/// @title Manager
/// @notice The DAO deployer and upgrade registry
contract Manager is IManager, UUPS, Ownable, ManagerStorageV1 {
    ///                                                          ///
    ///                          IMMUTABLES                      ///
    ///                                                          ///

    /// @notice The token implementation address
    address public immutable tokenImpl;

    /// @notice The metadata renderer implementation address
    address public immutable metadataImpl;

    /// @notice The auction house implementation address
    address public immutable auctionImpl;

    /// @notice The treasury implementation address
    address public immutable treasuryImpl;

    /// @notice The governor implementation address
    address public immutable governorImpl;

    /// @dev The keccak256 hash of the metadata proxy creation code and constructor arguments
    bytes32 private immutable metadataHash;

    /// @dev The keccak256 hash of the auction proxy creation code and constructor arguments
    bytes32 private immutable auctionHash;

    /// @dev The keccak256 hash of the treasury proxy creation code and constructor arguments
    bytes32 private immutable treasuryHash;

    /// @dev The keccak256 hash of the governor proxy creation code and constructor arguments
    bytes32 private immutable governorHash;

    ///                                                          ///
    ///                          CONSTRUCTOR                     ///
    ///                                                          ///

    constructor(
        address _tokenImpl,
        address _metadataImpl,
        address _auctionImpl,
        address _treasuryImpl,
        address _governorImpl
    ) payable initializer {
        tokenImpl = _tokenImpl;
        metadataImpl = _metadataImpl;
        auctionImpl = _auctionImpl;
        treasuryImpl = _treasuryImpl;
        governorImpl = _governorImpl;

        // Load the proxy creation code into memory once and reuse it for each hash
        bytes memory creationCode = type(ERC1967Proxy).creationCode;

        metadataHash = _proxyCodeHash(creationCode, _metadataImpl);
        auctionHash = _proxyCodeHash(creationCode, _auctionImpl);
        treasuryHash = _proxyCodeHash(creationCode, _treasuryImpl);
        governorHash = _proxyCodeHash(creationCode, _governorImpl);
    }

    ///                                                          ///
    ///                          INITIALIZER                     ///
    ///                                                          ///

    /// @notice Initializes ownership of the manager contract
    /// @param _owner The owner address
    function initialize(address _owner) external initializer {
        if (_owner == address(0)) revert ADDRESS_ZERO();

        __Ownable_init(_owner);
    }

    ///                                                          ///
    ///                           DAO DEPLOY                     ///
    ///                                                          ///

    /// @notice Deploys a DAO with a custom token, auction, and governance settings
    /// @param _founderParams The founder parameters
    /// @param _tokenParams The token parameters
    /// @param _auctionParams The auction parameters
    /// @param _govParams The governance parameters
    function deploy(
        FounderParams[] calldata _founderParams,
        TokenParams calldata _tokenParams,
        AuctionParams calldata _auctionParams,
        GovParams calldata _govParams
    )
        external
        returns (
            address token,
            address metadata,
            address auction,
            address treasury,
            address governor
        )
    {
        // The first founder receives the privileged roles across the DAO
        address founder = _founderParams[0].wallet;

        if (founder == address(0)) revert FOUNDER_REQUIRED();

        // Deploy the token first, as its address determines the salt for the other contracts
        token = address(new ERC1967Proxy(tokenImpl, ""));

        bytes32 salt = _salt(token);

        metadata = _deployProxy(metadataImpl, salt);
        auction = _deployProxy(auctionImpl, salt);
        treasury = _deployProxy(treasuryImpl, salt);
        governor = _deployProxy(governorImpl, salt);

        IToken(token).initialize(_founderParams, _tokenParams.initStrings, metadata, auction);
        IBaseMetadata(metadata).initialize(_tokenParams.initStrings, token, founder, treasury);
        IAuction(auction).initialize(token, founder, treasury, _auctionParams.duration, _auctionParams.reservePrice);
        ITreasury(treasury).initialize(governor, _govParams.timelockDelay);
        IGovernor(governor).initialize(
            treasury,
            token,
            founder,
            _govParams.votingDelay,
            _govParams.votingPeriod,
            _govParams.proposalThresholdBps,
            _govParams.quorumThresholdBps
        );

        emit DAODeployed(token, metadata, auction, treasury, governor);
    }

    ///                                                          ///
    ///                         DAO ADDRESSES                    ///
    ///                                                          ///

    /// @notice The deterministic addresses of a DAO's contracts, given its token
    /// @param _token The ERC-721 token address
    function getAddresses(address _token)
        external
        view
        returns (
            address metadata,
            address auction,
            address treasury,
            address governor
        )
    {
        bytes32 salt = _salt(_token);

        metadata = _computeAddress(salt, metadataHash);
        auction = _computeAddress(salt, auctionHash);
        treasury = _computeAddress(salt, treasuryHash);
        governor = _computeAddress(salt, governorHash);
    }

    ///                                                          ///
    ///                          DAO UPGRADES                    ///
    ///                                                          ///

    /// @notice If an implementation is a registered upgrade for a base implementation
    /// @param _baseImpl The base implementation address
    /// @param _upgradeImpl The upgrade implementation address
    function isRegisteredUpgrade(address _baseImpl, address _upgradeImpl) external view returns (bool) {
        return isUpgrade[_baseImpl][_upgradeImpl];
    }

    /// @notice Registers an implementation as a valid upgrade
    /// @param _baseImpl The base implementation address
    /// @param _upgradeImpl The upgrade implementation address
    function registerUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        isUpgrade[_baseImpl][_upgradeImpl] = true;

        emit UpgradeRegistered(_baseImpl, _upgradeImpl);
    }

    /// @notice Removes a registered upgrade
    /// @param _baseImpl The base implementation address
    /// @param _upgradeImpl The upgrade implementation address
    function removeUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        delete isUpgrade[_baseImpl][_upgradeImpl];

        emit UpgradeRemoved(_baseImpl, _upgradeImpl);
    }

    ///                                                          ///
    ///                           INTERNAL                       ///
    ///                                                          ///

    /// @dev Deploys a proxy pointing to the given implementation using CREATE2
    function _deployProxy(address _impl, bytes32 _saltValue) private returns (address) {
        return address(new ERC1967Proxy{ salt: _saltValue }(_impl, ""));
    }

    /// @dev The CREATE2 salt derived from a token address
    function _salt(address _token) private pure returns (bytes32) {
        return bytes32(uint256(uint160(_token)) << 96);
    }

    /// @dev The init code hash of a proxy pointing to the given implementation
    function _proxyCodeHash(bytes memory _creationCode, address _impl) private pure returns (bytes32) {
        return keccak256(abi.encodePacked(_creationCode, abi.encode(_impl, "")));
    }

    /// @dev The CREATE2 address of a proxy deployed by this contract
    function _computeAddress(bytes32 _saltValue, bytes32 _codeHash) private view returns (address) {
        bytes32 digest;

        // Hashes 0xff ++ address(this) ++ salt ++ codeHash in unallocated memory
        assembly {
            let ptr := mload(0x40)
            mstore8(ptr, 0xff)
            mstore(add(ptr, 0x01), shl(96, address()))
            mstore(add(ptr, 0x15), _saltValue)
            mstore(add(ptr, 0x35), _codeHash)
            digest := keccak256(ptr, 0x55)
        }

        return address(uint160(uint256(digest)));
    }

    /// @dev Restricts upgrades of the manager itself to the owner
    /// @param _newImpl The new implementation address
    function _authorizeUpgrade(address _newImpl) internal override onlyOwner {}
}
