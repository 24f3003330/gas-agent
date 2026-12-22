pragma solidity ^0.8.6;

import {ERC165} from "openzeppelin-contracts/utils/introspection/ERC165.sol";
import {IERC165} from "openzeppelin-contracts/utils/introspection/IERC165.sol";
import {Strings} from "openzeppelin-contracts/utils/Strings.sol";
import {Counters} from "openzeppelin-contracts/utils/Counters.sol";
import {IERC721Metadata} from "./interfaces/IERC721Metadata.sol";
import {IPluralProperty} from "./interfaces/IPluralProperty.sol";
import {Perwei, Period, Harberger} from "./Harberger.sol";

struct Assessment {
    address seller;
    uint256 startBlock;
    uint256 collateral;
    Perwei taxRate;
}

abstract contract PluralProperty is ERC165, IERC721Metadata, IPluralProperty {
    using Strings for uint256;
    using Counters for Counters.Counter;

    // Events
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);

    // State variables
    Counters.Counter private _tokenIds;
    string private _name;
    string private _symbol;

    mapping(uint256 => address) private _owners;
    mapping(uint256 => Assessment) private _assessments;
    mapping(uint256 => string) private _tokenURIs;

    // Constructor
    constructor(string memory name_, string memory symbol_) {
        _name = name_;
        _symbol = symbol_;
    }

    // ------------------------------------------------------------------------
    // ERC165
    // ------------------------------------------------------------------------
    function supportsInterface(bytes4 interfaceId)
        public
        view
        virtual
        override(ERC165)
        returns (bool)
    {
        return
            interfaceId == type(IERC721Metadata).interfaceId ||
            super.supportsInterface(interfaceId);
    }

    // ------------------------------------------------------------------------
    // IERC721Metadata
    // ------------------------------------------------------------------------
    function name() external view virtual override returns (string memory) {
        return _name;
    }

    function symbol() external view virtual override returns (string memory) {
        return _symbol;
    }

    function tokenURI(uint256 tokenId)
        external
        view
        virtual
        override
        returns (string memory)
    {
        if (!_exists(tokenId)) revert("tokenURI: token doesn't exist");
        return _tokenURIs[tokenId];
    }

    // ------------------------------------------------------------------------
    // Internal helpers
    // ------------------------------------------------------------------------
    function _exists(uint256 tokenId) internal view virtual returns (bool) {
        return _owners[tokenId] != address(0);
    }

    function ownerOf(uint256 tokenId)
        external
        view
        virtual
        returns (address)
    {
        address owner = _owners[tokenId];
        if (owner == address(0)) revert("ownerOf: token doesn't exist");
        return owner;
    }

    function _setTokenURI(uint256 _tokenId, string memory _tokenURI) internal virtual {
        if (!_exists(_tokenId)) revert("_setTokenURI: token doesn't exist");
        _tokenURIs[_tokenId] = _tokenURI;
    }

    // ------------------------------------------------------------------------
    // Assessment handling
    // ------------------------------------------------------------------------
    function getAssessment(uint256 tokenId)
        public
        view
        virtual
        returns (Assessment memory assessment)
    {
        if (!_exists(tokenId)) revert("getAssessment: token doesn't exist");
        return _assessments[tokenId];
    }

    function setTaxRate(uint256 tokenId, Perwei memory nextTaxRate) external virtual {
        Assessment storage a = _assessments[tokenId];
        if (a.taxRate.beneficiary != msg.sender) revert("setTaxRate: only beneficiary");
        if (nextTaxRate.beneficiary == address(0)) revert("setTaxRate: beneficiary not set");
        a.taxRate = nextTaxRate;
    }

    function getPrice(uint256 tokenId)
        external
        view
        virtual
        returns (uint256 price, uint256 taxes)
    {
        if (!_exists(tokenId)) revert("getPrice: token doesn't exist");
        Assessment memory a = _assessments[tokenId];
        (price, taxes) = Harberger.getNextPrice(a);
    }

    // ------------------------------------------------------------------------
    // Minting
    // ------------------------------------------------------------------------
    function mint(Perwei memory taxRate, string calldata uri)
        external
        payable
        virtual
        returns (uint256)
    {
        if (msg.value == 0) revert("mint: not enough ETH");
        if (taxRate.beneficiary == address(0)) revert("mint: beneficiary not set");

        _tokenIds.increment();
        uint256 tokenId = _tokenIds.current();

        _owners[tokenId] = msg.sender;
        _setTokenURI(tokenId, uri);

        _assessments[tokenId] = Assessment({
            seller: msg.sender,
            startBlock: block.number,
            collateral: msg.value,
            taxRate: taxRate
        });

        emit Transfer(address(0), msg.sender, tokenId);
        return tokenId;
    }

    // ------------------------------------------------------------------------
    // Tax settlement
    // ------------------------------------------------------------------------
    function _settleTaxes(uint256 tokenId)
        internal
        virtual
        returns (Assessment memory, uint256)
    {
        // Will revert if token does not exist
        Assessment memory a = getAssessment(tokenId);
        (uint256 nextPrice, uint256 taxes) = Harberger.getNextPrice(a);

        if (taxes > 0) {
            payable(a.taxRate.beneficiary).transfer(taxes);
        }

        // Prepare updated assessment
        a.startBlock = block.number;
        a.collateral = nextPrice;

        return (a, nextPrice);
    }

    // ------------------------------------------------------------------------
    // Top‑up collateral
    // ------------------------------------------------------------------------
    function topup(uint256 tokenId) external virtual payable {
        if (msg.value == 0) revert("topup: must send eth");

        (Assessment memory a, uint256 nextPrice) = _settleTaxes(tokenId);

        if (msg.sender != a.seller) revert("topup: only seller");
        if (msg.value <= nextPrice) revert("topup: msg.value too low");

        Assessment storage stored = _assessments[tokenId];
        stored.seller = msg.sender;
        stored.startBlock = block.number;
        stored.collateral = msg.value + nextPrice;
        stored.taxRate = a.taxRate;
    }

    // ------------------------------------------------------------------------
    // Withdraw collateral
    // ------------------------------------------------------------------------
    function withdraw(uint256 tokenId, uint256 amount) external virtual {
        (Assessment memory a, uint256 nextPrice) = _settleTaxes(tokenId);

        if (msg.sender != a.seller) revert("withdraw: only seller");
        if (amount > nextPrice) revert("withdraw: amount too big");

        // Transfer the requested amount to the seller
        payable(msg.sender).transfer(amount);

        Assessment storage stored = _assessments[tokenId];
        stored.seller = msg.sender;
        stored.startBlock = block.number;
        stored.collateral = nextPrice - amount;
        stored.taxRate = a.taxRate;
    }

    // ------------------------------------------------------------------------
    // Purchase token
    // ------------------------------------------------------------------------
    function buy(uint256 tokenId) external virtual payable {
        if (msg.value == 0) revert("buy: must send eth");

        (Assessment memory a, uint256 nextPrice) = _settleTaxes(tokenId);

        if (msg.value <= nextPrice) revert("buy: msg.value too low");

        // Pay the previous seller the remaining collateral
        payable(a.seller).transfer(nextPrice);

        address previousSeller = a.seller;
        _owners[tokenId] = msg.sender;

        Assessment storage stored = _assessments[tokenId];
        stored.seller = msg.sender;
        stored.startBlock = block.number;
        stored.collateral = msg.value;
        stored.taxRate = a.taxRate;

        emit Transfer(previousSeller, msg.sender, tokenId);
    }
}
