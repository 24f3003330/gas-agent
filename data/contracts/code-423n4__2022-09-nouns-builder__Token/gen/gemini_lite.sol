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
    address public immutable override manager;

    error ONLY_MANAGER();
    error INVALID_FOUNDER_OWNERSHIP();
    error ONLY_AUCTION();
    error NO_METADATA_GENERATED();
    error ONLY_OWNER();
    error INVALID_UPGRADE(address newImpl);

    constructor(address _manager) payable initializer {
        manager = _manager;
    }

    function initialize(
        IManager.FounderParams[] calldata _founders,
        bytes calldata _initStrings,
        address _metadataRenderer,
        address _auction
    ) external initializer {
        if (msg.sender != manager) {
            revert ONLY_MANAGER();
        }

        __Reentrancy_init();

        (string memory name, string memory symbol) = abi.decode(_initStrings, (string, string));
        __ERC721_init(name, symbol);

        settings.metadataRenderer = _metadataRenderer;
        settings.auction = _auction;

        uint256 numFounders = _founders.length;
        settings.numFounders = uint8(numFounders);

        uint256 totalOwnership;

        for (uint256 i = 0; i < numFounders; ++i) {
            IManager.FounderParams calldata founder = _founders[i];

            totalOwnership += founder.ownershipPct;

            if (founder.ownershipPct == 0) {
                continue;
            }

            founders[i] = Founder({
                wallet: founder.wallet,
                vestExpiry: founder.vestExpiry,
                ownershipPct: founder.ownershipPct
            });

            uint256 schedule = 100 / founder.ownershipPct;

            for (uint256 j = 0; j < founder.ownershipPct; ++j) {
                uint256 tokenId = schedule * j;
                tokenRecipient[tokenId] = founders[i];

                emit MintScheduled(tokenId, i, founders[i]);
            }
        }

        if (totalOwnership > 100) {
            revert INVALID_FOUNDER_OWNERSHIP();
        }

        settings.totalOwnership = uint8(totalOwnership);
    }

    function mint() external nonReentrant returns (uint256 tokenId) {
        if (msg.sender != settings.auction) {
            revert ONLY_AUCTION();
        }

        tokenId = settings.totalSupply++;

        uint256 baseId = tokenId % 100;
        Founder memory founder = tokenRecipient[baseId];

        address recipient;

        if (founder.wallet != address(0)) {
            if (block.timestamp < founder.vestExpiry) {
                recipient = founder.wallet;
            } else {
                delete tokenRecipient[baseId];
                recipient = settings.auction;
            }
        } else {
            recipient = settings.auction;
        }

        _mint(recipient, tokenId);

        try IBaseMetadata(settings.metadataRenderer).onMinted(tokenId) {} catch {
            revert NO_METADATA_GENERATED();
        }

        return tokenId;
    }

    function burn(uint256 _tokenId) external {
        if (msg.sender != settings.auction) {
            revert ONLY_AUCTION();
        }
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

    function getFounders() external view returns (Founder[] memory) {
        uint256 numFounders = settings.numFounders;
        Founder[] memory _founders = new Founder[](numFounders);
        for (uint256 i = 0; i < numFounders; ++i) {
            _founders[i] = founders[i];
        }
        return _founders;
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

    function _authorizeUpgrade(address newImplementation) internal view override {
        if (msg.sender != owner()) {
            revert ONLY_OWNER();
        }
        if (!IManager(manager).isUpgradeValid(address(this), newImplementation)) {
            revert INVALID_UPGRADE(newImplementation);
        }
    }
}
