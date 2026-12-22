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

    Counters.Counter internal tokenIds;
    string internal _name;
    string internal _symbol;

    mapping(uint256 => address) internal _owners;
    mapping(uint256 => Assessment) internal _assessments;
    mapping(uint256 => string) internal _tokenURIs;

    constructor(string memory name_, string memory symbol_) {
        _name = name_;
        _symbol = symbol_;
    }

    function supportsInterface(bytes4 interfaceId) public view virtual override(ERC165) returns (bool) {
        return interfaceId == type(IERC721Metadata).interfaceId || super.supportsInterface(interfaceId);
    }

    function name() external view virtual override returns (string memory) {
        return _name;
    }

    function symbol() external view virtual override returns (string memory) {
        return _symbol;
    }

    function _exists(uint256 tokenId) internal view virtual returns (bool) {
        return _owners[tokenId] != address(0);
    }

    function ownerOf(uint256 tokenId) external view virtual returns (address) {
        address owner = _owners[tokenId];
        require(owner != address(0), "ownerOf: token doesn't exist");
        return owner;
    }

    function tokenURI(uint256 tokenId) external view virtual override returns (string memory) {
        require(_exists(tokenId), "tokenURI: token doesn't exist");
        return _tokenURIs[tokenId];
    }

    function _setTokenURI(uint256 _tokenId, string memory _tokenURI) internal virtual {
        require(_exists(_tokenId), "_setTokenURI: token doesn't exist");
        _tokenURIs[_tokenId] = _tokenURI;
    }

    function getAssessment(uint256 tokenId) public view virtual returns (Assessment memory assessment) {
        require(_exists(tokenId), "getAssessment: token doesn't exist");
        return _assessments[tokenId];
    }

    function setTaxRate(uint256 tokenId, Perwei memory nextTaxRate) external {
        require(_exists(tokenId), "getAssessment: token doesn't exist");
        Assessment memory assessment = _assessments[tokenId];
        require(msg.sender == assessment.taxRate.beneficiary, "setTaxRate: only beneficiary");
        require(nextTaxRate.beneficiary != address(0), "setTaxRate: beneficiary not set");
        _assessments[tokenId].taxRate = nextTaxRate;
    }

    function getPrice(uint256 tokenId) external view virtual returns (uint256 price, uint256 taxes) {
        require(_exists(tokenId), "getPrice: token doesn't exist");
        Assessment memory assessment = _assessments[tokenId];
        Period memory period = Period({start: assessment.startBlock, end: block.number});
        return Harberger.getNextPrice(assessment.collateral, assessment.taxRate, period);
    }

    function mint(Perwei memory taxRate, string calldata uri) external payable virtual returns (uint256) {
        require(msg.value > 0, "mint: not enough ETH");
        require(taxRate.beneficiary != address(0), "mint: beneficiary not set");

        tokenIds.increment();
        uint256 newItemId = tokenIds.current();

        _owners[newItemId] = msg.sender;
        _tokenURIs[newItemId] = uri;
        _assessments[newItemId] = Assessment({
            seller: msg.sender,
            startBlock: block.number,
            collateral: msg.value,
            taxRate: taxRate
        });

        emit Transfer(address(0), msg.sender, newItemId);

        return newItemId;
    }

    function _settleTaxes(uint256 tokenId) internal virtual returns (Assessment memory, uint256) {
        Assessment memory assessment = getAssessment(tokenId);
        Period memory period = Period({start: assessment.startBlock, end: block.number});
        (uint256 nextPrice, uint256 taxes) = Harberger.pay(assessment.collateral, assessment.taxRate, period);

        if (taxes > 0) {
            (bool success, ) = payable(assessment.taxRate.beneficiary).call{value: taxes}("");
            require(success, "_settleTaxes: tax transfer failed");
        }

        assessment.collateral = nextPrice;
        assessment.startBlock = block.number;
        return (assessment, nextPrice);
    }

    function topup(uint256 tokenId) external virtual payable {
        require(_exists(tokenId), "getAssessment: token doesn't exist");
        require(msg.value > 0, "topup: must send eth");
        Assessment memory assessment = _assessments[tokenId];
        require(msg.sender == assessment.seller, "topup: only seller");

        (Assessment memory settledAssessment, uint256 nextPrice) = _settleTaxes(tokenId);
        require(msg.value > nextPrice, "topup: msg.value too low");

        settledAssessment.collateral = msg.value + nextPrice;
        settledAssessment.startBlock = block.number;
        _assessments[tokenId] = settledAssessment;
    }

    function withdraw(uint256 tokenId, uint256 amount) external virtual {
        require(_exists(tokenId), "getAssessment: token doesn't exist");
        Assessment memory assessment = _assessments[tokenId];
        require(msg.sender == assessment.seller, "withdraw: only seller");

        (Assessment memory settledAssessment, uint256 nextPrice) = _settleTaxes(tokenId);
        require(amount <= nextPrice, "withdraw: amount too big");

        settledAssessment.collateral = nextPrice - amount;
        settledAssessment.startBlock = block.number;
        _assessments[tokenId] = settledAssessment;

        (bool success, ) = payable(msg.sender).call{value: amount}("");
        require(success, "withdraw: transfer failed");
    }

    function buy(uint256 tokenId) external virtual payable {
        require(_exists(tokenId), "getAssessment: token doesn't exist");
        require(msg.value > 0, "buy: must send eth");
        Assessment memory assessment = _assessments[tokenId];

        (Assessment memory settledAssessment, uint256 nextPrice) = _settleTaxes(tokenId);
        require(msg.value > nextPrice, "buy: msg.value too low");

        address previousSeller = assessment.seller;

        settledAssessment.seller = msg.sender;
        settledAssessment.collateral = msg.value;
        settledAssessment.startBlock = block.number;
        _assessments[tokenId] = settledAssessment;
        _owners[tokenId] = msg.sender;

        if (nextPrice > 0) {
            (bool success, ) = payable(previousSeller).call{value: nextPrice}("");
            require(success, "buy: transfer to seller failed");
        }

        emit Transfer(previousSeller, msg.sender, tokenId);
    }
}
