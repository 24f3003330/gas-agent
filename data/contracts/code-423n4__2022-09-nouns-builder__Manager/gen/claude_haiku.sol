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

contract Manager is IManager, UUPS, Ownable, ManagerStorageV1 {
    /// @notice The Token implementation address
    address public immutable tokenImpl;

    /// @notice The Metadata implementation address
    address public immutable metadataImpl;

    /// @notice The Auction implementation address
    address public immutable auctionImpl;

    /// @notice The Treasury implementation address
    address public immutable treasuryImpl;

    /// @notice The Governor implementation address
    address public immutable governorImpl;

    /// @dev Keccak256 of the Metadata proxy creation code + constructor args
    bytes32 private immutable metadataHash;

    /// @dev Keccak256 of the Auction proxy creation code + constructor args
    bytes32 private immutable auctionHash;

    /// @dev Keccak256 of the Treasury proxy creation code + constructor args
    bytes32 private immutable treasuryHash;

    /// @dev Keccak256 of the Governor proxy creation code + constructor args
    bytes32 private immutable governorHash;

    /// @notice Sets the immutable implementation addresses and proxy bytecode hashes
    /// @param _tokenImpl The Token implementation address
    /// @param _metadataImpl The Metadata implementation address
    /// @param _auctionImpl The Auction implementation address
    /// @param _treasuryImpl The Treasury implementation address
    /// @param _governorImpl The Governor implementation address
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

        metadataHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_metadataImpl, ""))
        );
        auctionHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_auctionImpl, ""))
        );
        treasuryHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_treasuryImpl, ""))
        );
        governorHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_governorImpl, ""))
        );
    }

    /// @notice Initializes the owner of the Manager
    /// @param _owner The address to set as owner
    function initialize(address _owner) external initializer {
        if (_owner == address(0)) revert ADDRESS_ZERO();

        __Ownable_init(_owner);
    }

    /// @notice Deploys a complete DAO suite (Token, Metadata, Auction, Treasury, Governor)
    /// @param _founderParams The founder parameters
    /// @param _tokenParams The token parameters
    /// @param _auctionParams The auction parameters
    /// @param _govParams The governor parameters
    /// @return token The deployed Token proxy address
    /// @return metadata The deployed Metadata proxy address
    /// @return auction The deployed Auction proxy address
    /// @return treasury The deployed Treasury proxy address
    /// @return governor The deployed Governor proxy address
    function deploy(
        FounderParams[] calldata _founderParams,
        TokenParams calldata _tokenParams,
        AuctionParams calldata _auctionParams,
        GovParams calldata _govParams
    )
        external
        returns (address token, address metadata, address auction, address treasury, address governor)
    {
        if (_founderParams[0].wallet == address(0)) revert FOUNDER_REQUIRED();

        // Deploy the Token proxy without a salt
        token = address(new ERC1967Proxy(tokenImpl, ""));

        // Salt derived from the Token address
        bytes32 salt = bytes32(uint256(uint160(token)) << 96);

        // Deploy the remaining DAO components with the deterministic salt
        metadata = address(new ERC1967Proxy{ salt: salt }(metadataImpl, ""));
        auction = address(new ERC1967Proxy{ salt: salt }(auctionImpl, ""));
        treasury = address(new ERC1967Proxy{ salt: salt }(treasuryImpl, ""));
        governor = address(new ERC1967Proxy{ salt: salt }(governorImpl, ""));

        // Initialize each DAO component
        IToken(token).initialize(_founderParams, _tokenParams.initStrings, metadata, auction);

        IBaseMetadata(metadata).initialize(
            _tokenParams.initStrings,
            token,
            _founderParams[0].wallet,
            treasury
        );

        IAuction(auction).initialize(
            token,
            _founderParams[0].wallet,
            treasury,
            _auctionParams.duration,
            _auctionParams.reservePrice
        );

        ITreasury(treasury).initialize(governor, _govParams.timelockDelay);

        IGovernor(governor).initialize(
            treasury,
            token,
            _founderParams[0].wallet,
            _govParams.votingDelay,
            _govParams.votingPeriod,
            _govParams.proposalThresholdBps,
            _govParams.quorumThresholdBps
        );

        emit DAODeployed(token, metadata, auction, treasury, governor);
    }

    /// @notice Computes the deterministic addresses of the DAO components for a given Token
    /// @param _token The Token address
    /// @return metadata The calculated Metadata proxy address
    /// @return auction The calculated Auction proxy address
    /// @return treasury The calculated Treasury proxy address
    /// @return governor The calculated Governor proxy address
    function getAddresses(
        address _token
    ) external view returns (address metadata, address auction, address treasury, address governor) {
        bytes32 salt = bytes32(uint256(uint160(_token)) << 96);

        metadata = _computeAddress(salt, metadataHash);
        auction = _computeAddress(salt, auctionHash);
        treasury = _computeAddress(salt, treasuryHash);
        governor = _computeAddress(salt, governorHash);
    }

    /// @notice Checks whether an upgrade is registered for a base implementation
    /// @param _baseImpl The base implementation address
    /// @param _upgradeImpl The upgrade implementation address
    /// @return True if the upgrade is registered, false otherwise
    function isRegisteredUpgrade(address _baseImpl, address _upgradeImpl) external view returns (bool) {
        return isUpgrade[_baseImpl][_upgradeImpl];
    }

    /// @notice Registers an upgrade for a base implementation
    /// @param _baseImpl The base implementation address
    /// @param _upgradeImpl The upgrade implementation address
    function registerUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        isUpgrade[_baseImpl][_upgradeImpl] = true;

        emit UpgradeRegistered(_baseImpl, _upgradeImpl);
    }

    /// @notice Removes a previously registered upgrade for a base implementation
    /// @param _baseImpl The base implementation address
    /// @param _upgradeImpl The upgrade implementation address
    function removeUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        isUpgrade[_baseImpl][_upgradeImpl] = false;

        emit UpgradeRemoved(_baseImpl, _upgradeImpl);
    }

    /// @notice Authorizes an upgrade of the Manager itself (UUPS)
    /// @param _newImpl The new implementation address
    function _authorizeUpgrade(address _newImpl) internal override onlyOwner {}

    /// @dev Computes a CREATE2 address from the Manager, salt, and bytecode hash
    /// @param _salt The salt used for deployment
    /// @param _bytecodeHash The keccak256 hash of the proxy creation code + constructor args
    /// @return The computed address
    function _computeAddress(bytes32 _salt, bytes32 _bytecodeHash) private view returns (address) {
        return
            address(
                uint160(
                    uint256(
                        keccak256(abi.encodePacked(bytes1(0xff), address(this), _salt, _bytecodeHash))
                    )
                )
            );
    }
}
