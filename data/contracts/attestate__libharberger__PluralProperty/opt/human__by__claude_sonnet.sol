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
  uint256 private _tokenIds;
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

  function ownerOf(uint256 tokenId) external view virtual returns (address owner) {
    owner = _owners[tokenId];
    require(owner != address(0), "ownerOf: token doesn't exist");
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
    Assessment memory assessment = getAssessment(tokenId);
    require(
      msg.sender == assessment.taxRate.beneficiary,
      "setTaxRate: only beneficiary"
    );
    require(
      nextTaxRate.beneficiary != address(0),
      "setTaxRate: beneficiary not set"
    );
    assessment.taxRate = nextTaxRate;
    _assessments[tokenId] = assessment;
  }

  function getPrice(
    uint256 tokenId
  ) external view virtual returns (uint256 price, uint256 taxes) {
    require(_exists(tokenId), "getPrice: token doesn't exist");
    Assessment memory assessment = _assessments[tokenId];

    (price, taxes) = Harberger.getNextPrice(
      assessment.taxRate,
      Period(assessment.startBlock, block.number),
      assessment.collateral
    );
  }

  function mint(
    Perwei memory taxRate,
    string calldata uri
  ) external payable virtual returns (uint256 tokenId) {
    require(msg.value > 0, "mint: not enough ETH");
    require(taxRate.beneficiary != address(0), "mint: beneficiary not set");

    tokenId = _tokenIds;
    _owners[tokenId] = msg.sender;
    _setTokenURI(tokenId, uri);
    unchecked {
      ++_tokenIds;
    }

    _assessments[tokenId] = Assessment(
      msg.sender,
      block.number,
      msg.value,
      taxRate
    );

    emit Transfer(address(0), msg.sender, tokenId);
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

    assessment.startBlock = block.number;
    assessment.collateral = msg.value + nextPrice;
    _assessments[tokenId] = assessment;
  }

  function withdraw(uint256 tokenId, uint256 amount) external virtual {
    (
      Assessment memory assessment,
      uint256 nextPrice
    ) = _settleTaxes(tokenId);

    require(assessment.seller == msg.sender, "withdraw: only seller");
    require(amount <= nextPrice, "withdraw: amount too big");

    assessment.startBlock = block.number;
    unchecked {
      assessment.collateral = nextPrice - amount;
    }
    _assessments[tokenId] = assessment;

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

    address seller = assessment.seller;
    assessment.seller = msg.sender;
    assessment.startBlock = block.number;
    assessment.collateral = msg.value;
    _assessments[tokenId] = assessment;

    _owners[tokenId] = msg.sender;
    emit Transfer(seller, msg.sender, tokenId);

    payable(seller).transfer(nextPrice);
  }
}
