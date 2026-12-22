pragma solidity 0.8.15;

import { UUPS } from "../lib/proxy/UUPS.sol";
import { ReentrancyGuard } from "../lib/utils/ReentrancyGuard.sol";
import { ERC721Votes } from "../lib/token/ERC721Votes.sol";
import { ERC721 } from "../lib/token/ERC721.sol";
import { TokenStorageV1 } from "./storage/TokenStorageV1.sol";
import { IBaseMetadata } from "./metadata/interfaces/IBaseMetadata.sol";
import { IManager } from "../manager/IManager.sol";
import { IToken } from "./IToken.sol";

contract Token is IToken, UUPS, ReentrancyGuard, ERC721Votes, TokenStorageV1 {
    constructor(address _manager) payable initializer {
        manager = _manager;
    }

    function initialize(
        IManager.FounderParams[] calldata _founders,
        bytes calldata _initStrings,
        address _metadataRenderer,
        address _auction
    ) external initializer {
        if (msg.sender != manager) revert ONLY_MANAGER();

        __ReentrancyGuard_init();

        uint256 ownership;
        for (uint256 i; i < _founders.length; ) {
            uint256 founderPct = _founders[i].ownershipPct;
            if (founderPct != 0) {
                ownership += founderPct;
                if (ownership > 100) revert INVALID_FOUNDER_OWNERSHIP();

                Founder memory founder = Founder({
                    wallet: _founders[i].wallet,
                    vestExpiry: _founders[i].vestExpiry,
                    ownershipPct: _founders[i].ownershipPct
                });
                founders.push(founder);

                uint256 step = 100 / founderPct;
                for (uint256 j; j < founderPct; ) {
                    uint256 tokenId = j * step;
                    tokenRecipient[tokenId] = founder;
                    emit MintScheduled(tokenId, i, founder.wallet);
                    unchecked {
                        ++j;
                    }
                }
            }
            unchecked {
                ++i;
            }
        }

        settings.numFounders = uint8(_founders.length);
        settings.totalOwnership = uint8(ownership);

        (string memory name_, string memory symbol_) = abi.decode(_initStrings, (string, string));
        __ERC721_init(name_, symbol_);

        settings.metadataRenderer = _metadataRenderer;
        settings.auction = _auction;
    }

    function mint() external nonReentrant returns (uint256 tokenId) {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();

        tokenId = settings.totalSupply;
        while (true) {
            Founder memory recipient = tokenRecipient[tokenId % 100];
            if (recipient.wallet != address(0) && block.timestamp < recipient.vestExpiry) {
                _mint(recipient.wallet, tokenId);
                settings.totalSupply++;
                tokenId = settings.totalSupply;
            } else {
                if (recipient.wallet != address(0)) delete tokenRecipient[tokenId % 100];
                break;
            }
        }

        settings.totalSupply++;
        _mint(settings.auction, tokenId);
        if (!IBaseMetadata(settings.metadataRenderer).onMinted(tokenId)) {
            revert NO_METADATA_GENERATED();
        }
    }

    function burn(uint256 _tokenId) external {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();
        _burn(_tokenId);
    }

    function tokenURI(uint256 _tokenId) public view override(IToken, ERC721) returns (string memory) {
        return IBaseMetadata(settings.metadataRenderer).tokenURI(_tokenId);
    }

    function contractURI() public view override(IToken, ERC721) returns (string memory) {
        return IBaseMetadata(settings.metadataRenderer).contractURI();
    }

    function totalFounders() external view returns (uint256) {
        return settings.numFounders;
    }

    function totalFounderOwnership() external view returns (uint256) {
        return settings.totalOwnership;
    }

    function getFounder(uint256 _founderId) external view returns (Founder memory) {
        return founders[_founderId];
    }

    function getFounders() external view returns (Founder[] memory result) {
        result = new Founder[](settings.numFounders);
        for (uint256 i; i < settings.numFounders; ) {
            if (i < founders.length) result[i] = founders[i];
            unchecked {
                ++i;
            }
        }
    }

    function getScheduledRecipient(uint256 _tokenId) external view returns (Founder memory) {
        return tokenRecipient[_tokenId % 100];
    }

    function totalSupply() external view returns (uint256) {
        return settings.totalSupply;
    }

    function auction() external view returns (address) {
        return settings.auction;
    }

    function metadataRenderer() external view returns (address) {
        return settings.metadataRenderer;
    }

    function owner() public view returns (address) {
        return IBaseMetadata(settings.metadataRenderer).owner();
    }

    function _authorizeUpgrade(address newImpl) internal view override {
        if (msg.sender != owner()) revert ONLY_OWNER();
        if (!IManager(manager).isValidUpgrade(newImpl)) revert INVALID_UPGRADE(newImpl);
    }
}
