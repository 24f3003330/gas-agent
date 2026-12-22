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
    address public immutable tokenImpl;
    address public immutable metadataImpl;
    address public immutable auctionImpl;
    address public immutable treasuryImpl;
    address public immutable governorImpl;

    bytes32 private immutable _metadataBytecodeHash;
    bytes32 private immutable _auctionBytecodeHash;
    bytes32 private immutable _treasuryBytecodeHash;
    bytes32 private immutable _governorBytecodeHash;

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

        bytes memory proxyBytecode = type(ERC1967Proxy).creationCode;

        _metadataBytecodeHash = keccak256(
            abi.encodePacked(proxyBytecode, abi.encode(_metadataImpl, ""))
        );
        _auctionBytecodeHash = keccak256(
            abi.encodePacked(proxyBytecode, abi.encode(_auctionImpl, ""))
        );
        _treasuryBytecodeHash = keccak256(
            abi.encodePacked(proxyBytecode, abi.encode(_treasuryImpl, ""))
        );
        _governorBytecodeHash = keccak256(
            abi.encodePacked(proxyBytecode, abi.encode(_governorImpl, ""))
        );
    }

    function initialize(address _owner) external initializer {
        if (_owner == address(0)) revert ADDRESS_ZERO();
        __Ownable_init(_owner);
    }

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
        if (_founderParams.length == 0 || _founderParams[0].wallet == address(0)) {
            revert FOUNDER_REQUIRED();
        }

        address firstFounder = _founderParams[0].wallet;

        // 1. Deploy Token
        ERC1967Proxy tokenProxy = new ERC1967Proxy(
            tokenImpl,
            abi.encodeWithSelector(
                IToken.initialize.selector,
                _founderParams,
                _tokenParams
            )
        );
        token = address(tokenProxy);

        // Calculate deterministic salt
        bytes32 salt = bytes32(uint256(uint160(token)) << 96);

        // 2. Deploy Metadata
        ERC1967Proxy metadataProxy = new ERC1967Proxy{salt: salt}(
            metadataImpl,
            ""
        );
        metadata = address(metadataProxy);

        // 3. Deploy Auction
        ERC1967Proxy auctionProxy = new ERC1967Proxy{salt: salt}(
            auctionImpl,
            ""
        );
        auction = address(auctionProxy);

        // 4. Deploy Treasury
        ERC1967Proxy treasuryProxy = new ERC1967Proxy{salt: salt}(
            treasuryImpl,
            ""
        );
        treasury = address(treasuryProxy);

        // 5. Deploy Governor
        ERC1967Proxy governorProxy = new ERC1967Proxy{salt: salt}(
            governorImpl,
            ""
        );
        governor = address(governorProxy);

        // Initialize Metadata
        IBaseMetadata(metadata).initialize(
            _tokenParams.name,
            _tokenParams.symbol,
            _tokenParams.metadataRendererInit,
            token,
            firstFounder,
            treasury
        );

        // Initialize Auction
        IAuction(auction).initialize(
            token,
            firstFounder,
            treasury,
            _auctionParams.duration,
            _auctionParams.reservePrice,
            _auctionParams.timeBuffer,
            _auctionParams.minBidIncrementPercentage
        );

        // Initialize Treasury
        ITreasury(treasury).initialize(
            governor,
            _govParams.timelockDelay
        );

        // Initialize Governor
        IGovernor(governor).initialize(
            treasury,
            token,
            firstFounder,
            _govParams.votingDelay,
            _govParams.votingPeriod,
            _govParams.proposalThresholdBps,
            _govParams.quorumThresholdBps
        );

        // Complete Token initialization with metadata and auction addresses
        IToken(token).setMetadataAndAuction(metadata, auction);

        emit DAODeployed(token, metadata, auction, treasury, governor);
    }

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
        bytes32 salt = bytes32(uint256(uint160(_token)) << 96);

        metadata = _computeAddress(salt, _metadataBytecodeHash);
        auction = _computeAddress(salt, _auctionBytecodeHash);
        treasury = _computeAddress(salt, _treasuryBytecodeHash);
        governor = _computeAddress(salt, _governorBytecodeHash);
    }

    function isRegisteredUpgrade(address _baseImpl, address _upgradeImpl)
        external
        view
        returns (bool)
    {
        return isUpgrade[_baseImpl][_upgradeImpl];
    }

    function registerUpgrade(address _baseImpl, address _upgradeImpl)
        external
        onlyOwner
    {
        isUpgrade[_baseImpl][_upgradeImpl] = true;
        emit UpgradeRegistered(_baseImpl, _upgradeImpl);
    }

    function removeUpgrade(address _baseImpl, address _upgradeImpl)
        external
        onlyOwner
    {
        delete isUpgrade[_baseImpl][_upgradeImpl];
        emit UpgradeRemoved(_baseImpl, _upgradeImpl);
    }

    function _authorizeUpgrade(address _newImpl) internal override onlyOwner {}

    function _computeAddress(bytes32 _salt, bytes32 _bytecodeHash)
        private
        view
        returns (address)
    {
        return
            address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(
                                bytes1(0xff),
                                address(this),
                                _salt,
                                _bytecodeHash
                            )
                        )
                    )
                )
            );
    }
}
