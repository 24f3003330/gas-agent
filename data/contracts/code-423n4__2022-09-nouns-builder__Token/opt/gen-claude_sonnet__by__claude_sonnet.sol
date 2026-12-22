// SPDX-License-Identifier: MIT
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
/// @notice A DAO's ERC-721 governance token, with scheduled mints to vesting founders
contract Token is IToken, UUPS, ReentrancyGuard, ERC721Votes, TokenStorageV1 {
    ///                                                          ///
    ///                          IMMUTABLES                      ///
    ///                                                          ///

    /// @dev The contract upgrade manager
    IManager private immutable manager;

    ///                                                          ///
    ///                          CONSTRUCTOR                     ///
    ///                                                          ///

    /// @param _manager The contract upgrade manager address
    constructor(address _manager) payable initializer {
        manager = IManager(_manager);
    }

    ///                                                          ///
    ///                          INITIALIZER                     ///
    ///                                                          ///

    /// @notice Initializes a DAO's token contract
    /// @param _founders The founder allocations
    /// @param _initStrings The encoded token and metadata strings, beginning with the name and symbol
    /// @param _metadataRenderer The metadata renderer address
    /// @param _auction The auction house address
    function initialize(
        IManager.FounderParams[] calldata _founders,
        bytes calldata _initStrings,
        address _metadataRenderer,
        address _auction
    ) external initializer {
        if (msg.sender != address(manager)) revert ONLY_MANAGER();

        __ReentrancyGuard_init();

        _addFounders(_founders);

        (string memory _name, string memory _symbol) = abi.decode(_initStrings, (string, string));

        __ERC721_init(_name, _symbol);

        settings.metadataRenderer = IBaseMetadata(_metadataRenderer);
        settings.auction = _auction;
    }

    /// @dev Stores the founders and schedules their token allocations
    /// @param _founders The founder allocations
    function _addFounders(IManager.FounderParams[] calldata _founders) private {
        uint256 numFounders = _founders.length;
        uint256 totalOwnership;
        uint256 founderId;

        // The counters are bounded by the array length and by 100
        unchecked {
            for (uint256 i; i < numFounders; ++i) {
                IManager.FounderParams calldata params = _founders[i];

                uint256 founderPct = params.ownershipPct;

                if (founderPct == 0) continue;

                // Checked before adding, so oversized values cannot overflow or be truncated
                if (founderPct > 100 - totalOwnership) revert INVALID_FOUNDER_OWNERSHIP();

                totalOwnership += founderPct;

                Founder storage newFounder = founder[founderId];

                newFounder.wallet = params.wallet;
                newFounder.vestExpiry = uint32(params.vestExpiry);
                newFounder.ownershipPct = uint8(founderPct);

                _scheduleMints(founderId, newFounder, founderPct);

                ++founderId;
            }
        }

        settings.totalOwnership = uint8(totalOwnership);
        settings.numFounders = uint8(numFounders);
    }

    /// @dev Reserves a founder's base token ids
    /// A free slot always exists, as total ownership never exceeds 100
    /// @param _founderId The founder id
    /// @param _founder The stored founder, copied to memory once
    /// @param _founderPct The founder's ownership percentage, which is non-zero
    function _scheduleMints(
        uint256 _founderId,
        Founder memory _founder,
        uint256 _founderPct
    ) private {
        unchecked {
            uint256 schedule = 100 / _founderPct;
            uint256 baseTokenId;

            do {
                while (tokenRecipient[baseTokenId].ownershipPct != 0) {
                    baseTokenId = (baseTokenId + 1) % 100;
                }

                tokenRecipient[baseTokenId] = _founder;

                emit MintScheduled(baseTokenId, _founderId, _founder);

                baseTokenId = (baseTokenId + schedule) % 100;
            } while (--_founderPct != 0);
        }
    }

    ///                                                          ///
    ///                          MINT / BURN                     ///
    ///                                                          ///

    /// @notice Mints the next available token to the auction house, minting any scheduled founder tokens along the way
    /// @return tokenId The id of the token minted to the auction house
    function mint() external nonReentrant returns (uint256 tokenId) {
        address minter = settings.auction;

        if (msg.sender != minter) revert ONLY_AUCTION();

        do {
            unchecked {
                tokenId = settings.totalSupply++;
            }
        } while (_mintToFounder(tokenId));

        _mint(minter, tokenId);
    }

    /// @dev Mints the token to its scheduled founder if they are still vesting, clearing expired schedules
    /// @param _tokenId The token id
    /// @return Whether the token was minted to a founder
    function _mintToFounder(uint256 _tokenId) private returns (bool) {
        uint256 baseTokenId = _tokenId % 100;

        Founder memory recipient = tokenRecipient[baseTokenId];

        if (recipient.ownershipPct == 0) return false;

        if (block.timestamp < recipient.vestExpiry) {
            _mint(recipient.wallet, _tokenId);
            return true;
        }

        delete tokenRecipient[baseTokenId];
        return false;
    }

    /// @dev Mints a token and generates its metadata
    /// @param _to The recipient address
    /// @param _tokenId The token id
    function _mint(address _to, uint256 _tokenId) internal override {
        super._mint(_to, _tokenId);

        if (!settings.metadataRenderer.onMinted(_tokenId)) revert NO_METADATA_GENERATED();
    }

    /// @notice Burns a token
    /// @param _tokenId The token id
    function burn(uint256 _tokenId) external {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();

        _burn(_tokenId);
    }

    ///                                                          ///
    ///                            METADATA                      ///
    ///                                                          ///

    /// @notice The URI for a token
    /// @param _tokenId The token id
    function tokenURI(uint256 _tokenId) public view override(IToken, ERC721) returns (string memory) {
        return settings.metadataRenderer.tokenURI(_tokenId);
    }

    /// @notice The URI for the contract
    function contractURI() public view override(IToken, ERC721) returns (string memory) {
        return settings.metadataRenderer.contractURI();
    }

    ///                                                          ///
    ///                            FOUNDERS                      ///
    ///                                                          ///

    /// @notice The number of founders
    function totalFounders() external view returns (uint256) {
        return settings.numFounders;
    }

    /// @notice The total founder ownership percentage
    function totalFounderOwnership() external view returns (uint256) {
        return settings.totalOwnership;
    }

    /// @notice The details of a founder
    /// @param _founderId The founder id
    function getFounder(uint256 _founderId) external view returns (Founder memory) {
        return founder[_founderId];
    }

    /// @notice The details of all founders
    function getFounders() external view returns (Founder[] memory founders) {
        uint256 numFounders = settings.numFounders;

        founders = new Founder[](numFounders);

        for (uint256 i; i < numFounders; ) {
            founders[i] = founder[i];

            unchecked {
                ++i;
            }
        }
    }

    /// @notice The founder scheduled to receive a token id, regardless of vesting expiry
    /// @param _tokenId The token id
    function getScheduledRecipient(uint256 _tokenId) external view returns (Founder memory) {
        return tokenRecipient[_tokenId % 100];
    }

    ///                                                          ///
    ///                            SETTINGS                      ///
    ///                                                          ///

    /// @notice The total number of tokens ever minted
    function totalSupply() external view returns (uint256) {
        return settings.totalSupply;
    }

    /// @notice The auction house address
    function auction() external view returns (address) {
        return settings.auction;
    }

    /// @notice The metadata renderer address
    function metadataRenderer() external view returns (address) {
        return address(settings.metadataRenderer);
    }

    /// @notice The owner, as reported by the metadata renderer
    function owner() public view returns (address) {
        return settings.metadataRenderer.owner();
    }

    ///                                                          ///
    ///                            UPGRADE                       ///
    ///                                                          ///

    /// @dev Ensures the caller is the owner and the new implementation is a registered upgrade
    /// @param _newImpl The new implementation address
    function _authorizeUpgrade(address _newImpl) internal view override {
        if (msg.sender != owner()) revert ONLY_OWNER();

        if (!manager.isRegisteredUpgrade(_getImplementation(), _newImpl)) revert INVALID_UPGRADE(_newImpl);
    }
}
