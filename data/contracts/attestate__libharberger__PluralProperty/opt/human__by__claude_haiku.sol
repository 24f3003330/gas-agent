// SPDX-License-Identifier: GPL-3.0-or-later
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

  Counters.Counter private _tokenIds;
  string private _name;
  string private _symbol;

  mapping(uint256 => address) private _owners;
  mapping(uint256 => Assessment) private _assessments;
  mapping(uint256 => string) private _tokenURIs;

  constructor(
    string memory name_,
    string memory symbol_
  ) {
    _name = name_;
    _symbol = symbol_;
  }

  function supportsInterface(
    bytes4 interfaceId
  ) public view virtual override(ERC165) returns (bool) {
    return
      interfaceId == type(IERC721Metadata).interfaceId ||
      super.supportsInterface(interfaceId);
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

  function tokenURI(
    uint256 tokenId
  ) external view virtual override returns (string memory) {
    require(_exists(tokenId), "tokenURI: token doesn't exist");
    return _tokenURIs[tokenId];
  }

  function _setTokenURI(
    uint256 _tokenId,
    string memory _tokenURI
  ) internal virtual {
    require(_exists(_tokenId), "_setTokenURI: token doesn't exist");
    _tokenURIs[_tokenId] = _tokenURI;
  }

  function getAssessment(
    uint256 tokenId
  ) public view virtual returns (Assessment memory assessment) {
    require(_exists(tokenId), "getAssessment: token doesn't exist");
    assessment = _assessments[tokenId];
  }

  function setTaxRate(uint256 tokenId, Perwei memory nextTaxRate) external {
    require(_exists(tokenId), "getAssessment: token doesn't exist");
    Assessment storage assessment = _assessments[tokenId];
    require(
      msg.sender == assessment.taxRate.beneficiary,
      "setTaxRate: only beneficiary"
    );
    require(
      nextTaxRate.beneficiary != address(0),
      "setTaxRate: beneficiary not set"
    );
    assessment.taxRate = nextTaxRate;
  }

  function getPrice(
    uint256 tokenId
  ) external view virtual returns (uint256 price, uint256 taxes) {
    require(_exists(tokenId), "getPrice: token doesn't exist");
    Assessment storage assessment = _assessments[tokenId];

    (price, taxes) = Harberger.getNextPrice(
      assessment.taxRate,
      Period(assessment.startBlock, block.number),
      assessment.collateral
    );
  }

  function mint(
    Perwei memory taxRate,
    string calldata uri
  ) external payable virtual returns (uint256) {
    require(msg.value > 0, "mint: not enough ETH");
    require(taxRate.beneficiary != address(0), "mint: beneficiary not set");

    uint256 tokenId = _tokenIds.current();
    _owners[tokenId] = msg.sender;
    _setTokenURI(tokenId, uri);
    _tokenIds.increment();

    _assessments[tokenId] = Assessment(
      msg.sender,
      block.number,
      msg.value,
      taxRate
    );

    emit Transfer(address(0), msg.sender, tokenId);
    return tokenId;
  }

  function _settleTaxes(
    uint256 tokenId
  ) internal virtual returns (Assessment memory, uint256) {
    Assessment memory assessment = getAssessment(tokenId);
    (uint256 nextPrice, uint256 taxes) = Harberger.pay(
      assessment.taxRate,
      Period(assessment.startBlock, block.number),
      assessment.collateral
    );

    payable(assessment.taxRate.beneficiary).transfer(taxes);

    return (assessment, nextPrice);
  }

  function topup(uint256 tokenId) external virtual payable {
    require(msg.value > 0, "topup: must send eth");
    (
      Assessment memory assessment,
      uint256 nextPrice
    ) = _settleTaxes(tokenId);
    require(msg.value > nextPrice, "topup: msg.value too low");
    require(assessment.seller == msg.sender, "topup: only seller");

    Assessment storage stored = _assessments[tokenId];
    stored.seller = msg.sender;
    stored.startBlock = block.number;
    unchecked {
      // msg.value is bounded by total ETH supply and nextPrice < msg.value
      stored.collateral = msg.value + nextPrice;
    }
  }

  function withdraw(uint256 tokenId, uint256 amount) external virtual {
    (
      Assessment memory assessment,
      uint256 nextPrice
    ) = _settleTaxes(tokenId);

    require(assessment.seller == msg.sender, "withdraw: only seller");
    require(amount <= nextPrice, "withdraw: amount too big");

    Assessment storage stored = _assessments[tokenId];
    stored.seller = msg.sender;
    stored.startBlock = block.number;
    unchecked {
      // amount <= nextPrice was checked above
      stored.collateral = nextPrice - amount;
    }

    payable(msg.sender).transfer(amount);
  }

  function buy(
    uint256 tokenId
  ) external virtual payable {
    require(msg.value > 0, "buy: must send eth");
    (
      Assessment memory assessment,
      uint256 nextPrice
    ) = _settleTaxes(tokenId);
    require(msg.value > nextPrice, "buy: msg.value too low");

    Assessment storage stored = _assessments[tokenId];
    stored.seller = msg.sender;
    stored.startBlock = block.number;
    stored.collateral = msg.value;

    _owners[tokenId] = msg.sender;
    emit Transfer(assessment.seller, msg.sender, tokenId);

    payable(assessment.seller).transfer(nextPrice);
  }
}
