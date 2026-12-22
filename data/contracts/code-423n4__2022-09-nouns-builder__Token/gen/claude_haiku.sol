pragma solidity 0.8.15;

import { UUPS } from "../lib/proxy/UUPS.sol";
import { ReentrancyGuard } from "../lib/utils/ReentrancyGuard.sol";
import { ERC721Votes } from "../lib/token/ERC721Votes.sol";
import { ERC721 } from "../lib/token/ERC721.sol";
import { TokenStorageV1 } from "./storage/TokenStorageV1.sol";
import { IBaseMetadata } from "./metadata/interfaces/IBaseMetadata.sol";
import { IManager } from "../manager/IManager.sol";
import { IToken } from "./IToken.sol";

/// @title Token
/// @notice ERC-721 governance token for the DAO. Issues tokens through an auction house
///         while reserving a vesting schedule of token IDs for founders.
contract Token is IToken, UUPS, ReentrancyGuard, ERC721Votes, TokenStorageV1 {
    error ONLY_MANAGER();
    error ONLY_AUCTION();
    error ONLY_OWNER();
    error NO_METADATA_GENERATED();
    error INVALID_FOUNDER_OWNERSHIP();
    error INVALID_UPGRADE(address newImpl);

    /// @dev ERC-1967 implementation storage slot: keccak256("eip1967.proxy.implementation") - 1
    bytes32 private constant _IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    /// @notice The contract upgrade manager
    IManager private immutable manager;

    /// @notice Sets the immutable upgrade manager
    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

    /// @notice Initializes founders, vesting schedules, ERC721 metadata and integrations
    /// @dev Only callable by the manager
    function initialize(
        IManager.FounderParams[] calldata _founders,
        bytes calldata _initStrings,
        address _metadataRenderer,
        address _auction
    ) external initializer {
        if (msg.sender != address(manager)) revert ONLY_MANAGER();

        __ReentrancyGuard_init();

        (string memory name_, string memory symbol_) = abi.decode(_initStrings, (string, string));
        __ERC721_init(name_, symbol_);

        uint256 numFounders_ = _founders.length;
        uint256 totalOwnership;

        for (uint256 i; i < numFounders_; ) {
            uint256 pct = _founders[i].ownershipPct;

            // Founders with zero ownership are skipped in the vesting calculation
            if (pct != 0) {
                // totalOwnership never exceeds 100 here, so this subtraction cannot underflow
                if (pct > 100 - totalOwnership) revert INVALID_FOUNDER_OWNERSHIP();
                totalOwnership += pct;

                _scheduleFounder(_founders[i]);
            }

            unchecked {
                ++i;
            }
        }

        settings.metadataRenderer = _metadataRenderer;
        settings.auction = _auction;
        settings.totalOwnership = uint8(totalOwnership);
        settings.numFounders = uint8(numFounders_);
    }

    /// @notice Mints the next token to the auction house, skipping token IDs reserved
    ///         for founders who are still vesting
    /// @return tokenId The ID of the token minted to the auction house
    function mint() external nonReentrant returns (uint256 tokenId) {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();

        bool reserved = true;
        while (reserved) {
            tokenId = settings.totalSupply;
            settings.totalSupply = tokenId + 1;
            reserved = _mintToFounderIfVesting(tokenId);
        }

        _mintWithMetadata(settings.auction, tokenId);
    }

    /// @notice Burns a token
    /// @dev Only callable by the auction house
    function burn(uint256 _tokenId) external {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();

        _burn(_tokenId);
    }

    /// @notice Returns the URI for a token
    function tokenURI(uint256 _tokenId) public view override(IToken, ERC721) returns (string memory) {
        return IBaseMetadata(settings.metadataRenderer).tokenURI(_tokenId);
    }

    /// @notice Returns the URI for the contract
    function contractURI() public view override(IToken, ERC721) returns (string memory) {
        return IBaseMetadata(settings.metadataRenderer).contractURI();
    }

    /// @notice Returns the number of founders
    function totalFounders() external view returns (uint256) {
        return uint256(settings.numFounders);
    }

    /// @notice Returns the total percentage ownership allocated to founders
    function totalFounderOwnership() external view returns (uint256) {
        return uint256(settings.totalOwnership);
    }

    /// @notice Returns the founder at the given index
    function getFounder(uint256 _founderId) external view returns (Founder memory) {
        return founders[_founderId];
    }

    /// @notice Returns all founders, sized to the registered founder count
    /// @dev Indices without a populated founder entry are returned as empty structs
    function getFounders() external view returns (Founder[] memory result) {
        uint256 n = uint256(settings.numFounders);
        uint256 stored = founders.length;

        result = new Founder[](n);
        for (uint256 i; i < n; ) {
            if (i < stored) {
                result[i] = founders[i];
            }

            unchecked {
                ++i;
            }
        }
    }

    /// @notice Returns the founder scheduled to receive the token with the given ID
    /// @dev Does not check vesting expiry
    function getScheduledRecipient(uint256 _tokenId) external view returns (Founder memory) {
        return tokenRecipient[_tokenId % 100];
    }

    /// @notice Returns the total number of tokens ever minted
    function totalSupply() external view returns (uint256) {
        return settings.totalSupply;
    }

    /// @notice Returns the auction house address
    function auction() external view returns (address) {
        return settings.auction;
    }

    /// @notice Returns the metadata renderer address
    function metadataRenderer() external view returns (address) {
        return settings.metadataRenderer;
    }

    /// @notice Returns the owner, as reported by the metadata renderer
    function owner() public view returns (address) {
        return IBaseMetadata(settings.metadataRenderer).owner();
    }

    /// @dev Authorizes an upgrade. Caller must be the owner and the manager must
    ///      recognize the upgrade path from the current implementation.
    function _authorizeUpgrade(address _newImpl) internal view override {
        if (msg.sender != owner()) revert ONLY_OWNER();

        bytes32 slot = _IMPLEMENTATION_SLOT;
        address currentImpl;
        assembly {
            currentImpl := sload(slot)
        }

        if (!manager.isRegisteredUpgrade(currentImpl, _newImpl)) revert INVALID_UPGRADE(_newImpl);
    }

    /// @dev Records a founder and schedules their vesting token IDs
    function _scheduleFounder(IManager.FounderParams calldata _params) private {
        uint256 founderId = founders.length;

        Founder memory founder = Founder({
            wallet: _params.wallet,
            vestExpiry: _params.vestExpiry,
            ownershipPct: uint8(_params.ownershipPct)
        });
        founders.push(founder);

        uint256 pct = _params.ownershipPct;
        uint256 schedule = 100 / pct;

        // Base token IDs: 0, schedule, 2 * schedule, ... (pct entries in total)
        for (uint256 j; j < pct; ) {
            uint256 baseTokenId = schedule * j;

            // Probe forward past slots already reserved by another founder
            while (tokenRecipient[baseTokenId].wallet != address(0)) {
                baseTokenId = (baseTokenId + 1) % 100;
            }

            tokenRecipient[baseTokenId] = founder;
            emit MintScheduled(baseTokenId, founderId, _params);

            unchecked {
                ++j;
            }
        }
    }

    /// @dev If the token ID is reserved for a founder still within vesting, mints it to
    ///      the founder and returns true. Otherwise clears any expired reservation and
    ///      returns false.
    function _mintToFounderIfVesting(uint256 _tokenId) private returns (bool) {
        uint256 baseTokenId = _tokenId % 100;
        Founder memory founder = tokenRecipient[baseTokenId];

        if (founder.wallet == address(0)) return false;

        if (block.timestamp >= founder.vestExpiry) {
            delete tokenRecipient[baseTokenId];
            return false;
        }

        _mintWithMetadata(founder.wallet, _tokenId);
        return true;
    }

    /// @dev Mints a token and generates its metadata
    function _mintWithMetadata(address _to, uint256 _tokenId) private {
        _mint(_to, _tokenId);

        if (!IBaseMetadata(settings.metadataRenderer).onMinted(_tokenId)) {
            revert NO_METADATA_GENERATED();
        }
    }
}
