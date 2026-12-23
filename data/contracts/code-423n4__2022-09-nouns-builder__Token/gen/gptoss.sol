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
    /* -------------------------------------------------------------------------- */
    /*                                   Errors                                   */
    /* -------------------------------------------------------------------------- */
    error ONLY_MANAGER();
    error INVALID_FOUNDER_OWNERSHIP();
    error ONLY_AUCTION();
    error NO_METADATA_GENERATED();
    error ONLY_OWNER();
    error INVALID_UPGRADE(address newImpl);

    /* -------------------------------------------------------------------------- */
    /*                                   Events                                   */
    /* -------------------------------------------------------------------------- */
    event MintScheduled(uint256 tokenId, uint256 founderId, Founder founder);

    /* -------------------------------------------------------------------------- */
    /*                               Immutable State                               */
    /* -------------------------------------------------------------------------- */
    address public immutable manager;

    /* -------------------------------------------------------------------------- */
    /*                               Constructor                                   */
    /* -------------------------------------------------------------------------- */
    constructor(address _manager) payable initializer {
        manager = _manager;
    }

    /* -------------------------------------------------------------------------- */
    /*                               Initializer                                   */
    /* -------------------------------------------------------------------------- */
    function initialize(
        IManager.FounderParams[] calldata _founders,
        bytes calldata _initStrings,
        address _metadataRenderer,
        address _auction
    ) external initializer {
        if (msg.sender != manager) revert ONLY_MANAGER();

        // Decode name and symbol from _initStrings (assume abi.encode(name, symbol))
        (string memory name_, string memory symbol_) = abi.decode(_initStrings, (string, string));

        // Initialize ERC721 (assumes ERC721 has an initializer)
        __ERC721_init(name_, symbol_);
        __ERC721Votes_init();

        // Initialize ReentrancyGuard (if needed)
        __ReentrancyGuard_init();

        uint256 totalOwnership;
        uint256 numFoundersInput = _founders.length;

        // Process founders
        for (uint256 i = 0; i < numFoundersInput; ++i) {
            IManager.FounderParams calldata fp = _founders[i];
            totalOwnership += fp.ownershipPct;

            if (fp.ownershipPct == 0) {
                // Still counted in numFounders but not stored nor scheduled
                continue;
            }

            // Store founder
            founders.push(Founder({
                wallet: fp.wallet,
                vestExpiry: fp.vestExpiry,
                ownershipPct: fp.ownershipPct
            }));
            uint256 founderIdx = founders.length - 1;

            // Schedule vesting tokens
            uint256 step = 100 / fp.ownershipPct; // integer division
            for (uint256 j = 0; j < fp.ownershipPct; ++j) {
                uint256 baseId = (step * j) % 100;
                tokenRecipient[baseId] = Founder({
                    wallet: fp.wallet,
                    vestExpiry: fp.vestExpiry,
                    ownershipPct: fp.ownershipPct
                });
                emit MintScheduled(baseId, founderIdx, tokenRecipient[baseId]);
            }
        }

        if (totalOwnership > 100) revert INVALID_FOUNDER_OWNERSHIP();

        // Store settings
        settings.totalSupply = 0;
        settings.numFounders = uint8(numFoundersInput); // per spec, overwrite with input length
        settings.totalOwnership = totalOwnership;
        settings.metadataRenderer = _metadataRenderer;
        settings.auction = _auction;
    }

    /* -------------------------------------------------------------------------- */
    /*                                   Mint                                     */
    /* -------------------------------------------------------------------------- */
    function mint() external nonReentrant returns (uint256 tokenId) {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();

        tokenId = settings.totalSupply;
        uint256 baseId = tokenId % 100;
        Founder memory scheduled = tokenRecipient[baseId];

        address recipient;
        if (scheduled.wallet != address(0)) {
            if (block.timestamp < scheduled.vestExpiry) {
                recipient = scheduled.wallet;
            } else {
                // Vesting expired, clear reservation
                delete tokenRecipient[baseId];
                recipient = settings.auction;
            }
        } else {
            recipient = settings.auction;
        }

        // Mint the token
        _safeMint(recipient, tokenId);

        // Verify metadata generation (optional, based on renderer implementation)
        bool ok = true;
        try IBaseMetadata(settings.metadataRenderer).onMinted(tokenId) returns (bool success) {
            ok = success;
        } catch {
            ok = false;
        }
        if (!ok) revert NO_METADATA_GENERATED();

        settings.totalSupply += 1;
    }

    /* -------------------------------------------------------------------------- */
    /*                                   Burn                                     */
    /* -------------------------------------------------------------------------- */
    function burn(uint256 _tokenId) external {
        if (msg.sender != settings.auction) revert ONLY_AUCTION();
        _burn(_tokenId);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Token Metadata                               */
    /* -------------------------------------------------------------------------- */
    function tokenURI(uint256 _tokenId)
        public
        view
        override(IToken, ERC721)
        returns (string memory)
    {
        return IBaseMetadata(settings.metadataRenderer).tokenURI(_tokenId);
    }

    function contractURI()
        public
        view
        override(IToken, ERC721)
        returns (string memory)
    {
        return IBaseMetadata(settings.metadataRenderer).contractURI();
    }

    /* -------------------------------------------------------------------------- */
    /*                               View Functions                               */
    /* -------------------------------------------------------------------------- */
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
        uint256 len = settings.numFounders;
        Founder[] memory arr = new Founder[](len);
        for (uint256 i = 0; i < len; ++i) {
            if (i < founders.length) {
                arr[i] = founders[i];
            } else {
                // empty struct for skipped zero‑ownership founders
                arr[i] = Founder({wallet: address(0), vestExpiry: 0, ownershipPct: 0});
            }
        }
        return arr;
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

    /* -------------------------------------------------------------------------- */
    /*                         Upgrade Authorization Logic                        */
    /* -------------------------------------------------------------------------- */
    function _authorizeUpgrade(address newImplementation) internal override {
        if (msg.sender != owner()) revert ONLY_OWNER();
        if (!IManager(manager).isValidUpgrade(newImplementation)) revert INVALID_UPGRADE(newImplementation);
    }
}
