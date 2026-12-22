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

    bytes32 private immutable metadataProxyHash;
    bytes32 private immutable auctionProxyHash;
    bytes32 private immutable treasuryProxyHash;
    bytes32 private immutable governorProxyHash;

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

        metadataProxyHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_metadataImpl, bytes("")))
        );
        auctionProxyHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_auctionImpl, bytes("")))
        );
        treasuryProxyHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_treasuryImpl, bytes("")))
        );
        governorProxyHash = keccak256(
            abi.encodePacked(type(ERC1967Proxy).creationCode, abi.encode(_governorImpl, bytes("")))
        );
    }

    function initialize(address _owner) external initializer {
        if (_owner == address(0)) revert ADDRESS_ZERO();
        _transferOwnership(_owner);
    }

    function deploy(
        FounderParams[] calldata _founderParams,
        TokenParams calldata _tokenParams,
        AuctionParams calldata _auctionParams,
        GovParams calldata _govParams
    )
        external
        returns (address token, address metadata, address auction, address treasury, address governor)
    {
        if (_founderParams.length == 0 || _founderParams[0].wallet == address(0)) {
            revert FOUNDER_REQUIRED();
        }

        token = address(new ERC1967Proxy(tokenImpl, ""));
        bytes32 salt = bytes32(uint256(uint160(token)) << 96);

        metadata = address(new ERC1967Proxy{salt: salt}(metadataImpl, ""));
        auction = address(new ERC1967Proxy{salt: salt}(auctionImpl, ""));
        treasury = address(new ERC1967Proxy{salt: salt}(treasuryImpl, ""));
        governor = address(new ERC1967Proxy{salt: salt}(governorImpl, ""));

        IToken(token).initialize(_founderParams, _tokenParams, metadata, auction);
        IBaseMetadata(metadata).initialize(
            _tokenParams, token, _founderParams[0].wallet, treasury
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
            _govParams.proposalThreshold,
            _govParams.quorumThreshold
        );

        emit DAODeployed(token, metadata, auction, treasury, governor);
    }

    function getAddresses(address _token)
        external
        view
        returns (address metadata, address auction, address treasury, address governor)
    {
        bytes32 salt = bytes32(uint256(uint160(_token)) << 96);
        metadata = _create2Address(salt, metadataProxyHash);
        auction = _create2Address(salt, auctionProxyHash);
        treasury = _create2Address(salt, treasuryProxyHash);
        governor = _create2Address(salt, governorProxyHash);
    }

    function isRegisteredUpgrade(address _baseImpl, address _upgradeImpl)
        external
        view
        returns (bool)
    {
        return isUpgrade[_baseImpl][_upgradeImpl];
    }

    function registerUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        isUpgrade[_baseImpl][_upgradeImpl] = true;
        emit UpgradeRegistered(_baseImpl, _upgradeImpl);
    }

    function removeUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        delete isUpgrade[_baseImpl][_upgradeImpl];
        emit UpgradeRemoved(_baseImpl, _upgradeImpl);
    }

    function _authorizeUpgrade(address) internal override onlyOwner {}

    function _create2Address(bytes32 salt, bytes32 bytecodeHash)
        private
        view
        returns (address)
    {
        return address(uint160(uint256(keccak256(abi.encodePacked(
            bytes1(0xff), address(this), salt, bytecodeHash
        )))));
    }
}
