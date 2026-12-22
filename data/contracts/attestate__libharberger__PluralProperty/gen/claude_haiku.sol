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

/**
 * @dev Abstract ERC721 implementation with Harberger-style taxation.
 *      Taxes accrue per block on the collateral at the rate stored in `Perwei.rate`
 *      (scaled by 1e18, i.e. perwei per block) and are paid to `Perwei.beneficiary`.
 *      Tax math uses integer division, so results are rounded down.
 */
abstract contract PluralProperty is ERC165, IERC721Metadata, IPluralProperty {
    using Strings for uint256;
    using Counters for Counters.Counter;

    Counters.Counter internal tokenIds;
    string internal _name;
    string internal _symbol;
    mapping(uint256 => address) internal owners;
    mapping(uint256 => Assessment) internal assessments;
    mapping(uint256 => string) internal tokenURIs;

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
        return owners[tokenId] != address(0);
    }

    function ownerOf(uint256 tokenId) external view virtual returns (address) {
        address owner = owners[tokenId];
        require(owner != address(0), "ownerOf: token doesn't exist");
        return owner;
    }

    function tokenURI(uint256 tokenId) external view virtual override returns (string memory) {
        require(_exists(tokenId), "tokenURI: token doesn't exist");
        return tokenURIs[tokenId];
    }

    function _setTokenURI(uint256 _tokenId, string memory _tokenURI) internal virtual {
        require(_exists(_tokenId), "_setTokenURI: token doesn't exist");
        tokenURIs[_tokenId] = _tokenURI;
    }

    function getAssessment(uint256 tokenId) public view virtual returns (Assessment memory assessment) {
        require(_exists(tokenId), "getAssessment: token doesn't exist");
        return assessments[tokenId];
    }

    function setTaxRate(uint256 tokenId, Perwei memory nextTaxRate) external {
        require(assessments[tokenId].taxRate.beneficiary == msg.sender, "setTaxRate: only beneficiary");
        require(nextTaxRate.beneficiary != address(0), "setTaxRate: beneficiary not set");
        assessments[tokenId].taxRate = nextTaxRate;
    }

    function getPrice(uint256 tokenId) external view virtual returns (uint256 price, uint256 taxes) {
        require(_exists(tokenId), "getPrice: token doesn't exist");
        Assessment memory assessment = assessments[tokenId];
        taxes = _taxesOwed(assessment);
        price = assessment.collateral - taxes;
    }

    function mint(Perwei memory taxRate, string calldata uri) external payable virtual returns (uint256) {
        require(msg.value != 0, "mint: not enough ETH");
        require(taxRate.beneficiary != address(0), "mint: beneficiary not set");

        tokenIds.increment();
        uint256 tokenId = tokenIds.current();

        owners[tokenId] = msg.sender;
        tokenURIs[tokenId] = uri;
        assessments[tokenId] = Assessment({
            seller: msg.sender,
            startBlock: block.number,
            collateral: msg.value,
            taxRate: taxRate
        });

        emit Transfer(address(0), msg.sender, tokenId);
        return tokenId;
    }

    function _settleTaxes(uint256 tokenId) internal virtual returns (Assessment memory, uint256) {
        Assessment memory assessment = getAssessment(tokenId);
        uint256 taxes = _taxesOwed(assessment);
        uint256 nextPrice = assessment.collateral - taxes;

        if (taxes > 0) {
            payable(assessment.taxRate.beneficiary).transfer(taxes);
        }

        return (assessment, nextPrice);
    }

    function topup(uint256 tokenId) external virtual payable {
        require(msg.value != 0, "topup: must send eth");

        (, uint256 nextPrice) = _settleTaxes(tokenId);
        require(msg.value > nextPrice, "topup: msg.value too low");
        require(assessments[tokenId].seller == msg.sender, "topup: only seller");

        Assessment storage assessment = assessments[tokenId];
        assessment.startBlock = block.number;
        assessment.collateral = msg.value + nextPrice;
    }

    function withdraw(uint256 tokenId, uint256 amount) external virtual {
        (Assessment memory assessment, uint256 nextPrice) = _settleTaxes(tokenId);
        require(assessment.seller == msg.sender, "withdraw: only seller");
        require(amount <= nextPrice, "withdraw: amount too big");

        Assessment storage stored = assessments[tokenId];
        stored.startBlock = block.number;
        stored.collateral = nextPrice - amount;

        payable(msg.sender).transfer(amount);
    }

    function buy(uint256 tokenId) external virtual payable {
        require(msg.value != 0, "buy: must send eth");

        (Assessment memory assessment, uint256 nextPrice) = _settleTaxes(tokenId);
        require(msg.value > nextPrice, "buy: msg.value too low");

        address previousSeller = assessment.seller;

        owners[tokenId] = msg.sender;
        Assessment storage stored = assessments[tokenId];
        stored.seller = msg.sender;
        stored.startBlock = block.number;
        stored.collateral = msg.value;

        emit Transfer(previousSeller, msg.sender, tokenId);

        payable(previousSeller).transfer(nextPrice);
    }

    function _taxesOwed(Assessment memory assessment) internal view virtual returns (uint256) {
        uint256 elapsed = block.number - assessment.startBlock;
        uint256 owed = (assessment.collateral * assessment.taxRate.rate * elapsed) / 1e18;
        return owed > assessment.collateral ? assessment.collateral : owed;
    }
}
