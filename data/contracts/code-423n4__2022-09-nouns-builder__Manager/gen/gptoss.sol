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
    // immutable implementation addresses (public getters generated automatically)
    address public immutable tokenImpl;
    address public immutable metadataImpl;
    address public immutable auctionImpl;
    address public immutable treasuryImpl;
    address public immutable governorImpl;

    /**
     * @dev Constructor sets immutable implementation addresses and pre‑computes the
     *      CREATE2 bytecode hashes for the proxy contracts.
     *
     *      The `initializer` modifier ensures this logic runs only once in the
     *      upgradeable context.
     */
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

        // Compute immutable bytecode hashes for deterministic address calculation.
        metadataProxyBytecodeHash = keccak256(
            abi.encodePacked(
                type(ERC1967Proxy).creationCode,
                abi.encode(_metadataImpl, "")
            )
        );
        auctionProxyBytecodeHash = keccak256(
            abi.encodePacked(
                type(ERC1967Proxy).creationCode,
                abi.encode(_auctionImpl, "")
            )
        );
        treasuryProxyBytecodeHash = keccak256(
            abi.encodePacked(
                type(ERC1967Proxy).creationCode,
                abi.encode(_treasuryImpl, "")
            )
        );
        governorProxyBytecodeHash = keccak256(
            abi.encodePacked(
                type(ERC1967Proxy).creationCode,
                abi.encode(_governorImpl, "")
            )
        );
    }

    /**
     * @dev Initialise the contract's ownership. Can be called only once.
     */
    function initialize(address _owner) external initializer {
        if (_owner == address(0)) revert ADDRESS_ZERO();
        _transferOwnership(_owner);
    }

    /**
     * @dev Deploy a full DAO suite (Token, Metadata, Auction, Treasury, Governor)
     *      and initialise each component.
     */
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
        // Founder validation
        if (_founderParams.length == 0 || _founderParams[0].wallet == address(0)) {
            revert FOUNDER_REQUIRED();
        }

        // Deploy Token proxy (no salt)
        token = address(new ERC1967Proxy(tokenImpl, ""));

        // Deterministic salt derived from the token address
        bytes32 salt = bytes32(uint256(uint160(token)) << 96);

        // Deploy remaining proxies with the same salt
        metadata = address(new ERC1967Proxy{salt: salt}(metadataImpl, ""));
        auction = address(new ERC1967Proxy{salt: salt}(auctionImpl, ""));
        treasury = address(new ERC1967Proxy{salt: salt}(treasuryImpl, ""));
        governor = address(new ERC1967Proxy{salt: salt}(governorImpl, ""));

        // Initialise Token
        IToken(token).initialize(_founderParams, _tokenParams, metadata, auction);

        // Initialise Metadata
        IBaseMetadata(metadata).initialize(
            _tokenParams.name,
            _tokenParams.symbol,
            token,
            _founderParams[0].wallet,
            treasury
        );

        // Initialise Auction
        IAuction(auction).initialize(
            token,
            _founderParams[0].wallet,
            treasury,
            _auctionParams.duration,
            _auctionParams.reservePrice
        );

        // Initialise Treasury
        ITreasury(treasury).initialize(governor, _govParams.timelockDelay);

        // Initialise Governor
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

    /**
     * @dev Predict the deterministic addresses of the DAO components for a given token.
     */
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

        metadata = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(this),
                            salt,
                            metadataProxyBytecodeHash
                        )
                    )
                )
            )
        );

        auction = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(this),
                            salt,
                            auctionProxyBytecodeHash
                        )
                    )
                )
            )
        );

        treasury = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(this),
                            salt,
                            treasuryProxyBytecodeHash
                        )
                    )
                )
            )
        );

        governor = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(this),
                            salt,
                            governorProxyBytecodeHash
                        )
                    )
                )
            )
        );
    }

    /**
     * @dev Check if an upgrade implementation is registered for a base implementation.
     */
    function isRegisteredUpgrade(address _baseImpl, address _upgradeImpl)
        external
        view
        returns (bool)
    {
        return isUpgrade[_baseImpl][_upgradeImpl];
    }

    /**
     * @dev Register a new upgrade implementation for a base implementation.
     */
    function registerUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        isUpgrade[_baseImpl][_upgradeImpl] = true;
        emit UpgradeRegistered(_baseImpl, _upgradeImpl);
    }

    /**
     * @dev Remove a previously registered upgrade implementation.
     */
    function removeUpgrade(address _baseImpl, address _upgradeImpl) external onlyOwner {
        isUpgrade[_baseImpl][_upgradeImpl] = false;
        emit UpgradeRemoved(_baseImpl, _upgradeImpl);
    }

    /**
     * @dev UUPS upgrade authorization – only the owner may upgrade the Manager contract.
     */
    function _authorizeUpgrade(address /*_newImpl*/) internal override onlyOwner {}
}
