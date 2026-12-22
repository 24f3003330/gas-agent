pragma solidity >=0.8.0;

import {IERC20} from "./interfaces/IERC20.sol";
import {IERC721TokenReceiver} from "./interfaces/IERC721TokenReceiver.sol";
import {FixedPointMathLib} from "@solmate/utils/FixedPointMathLib.sol";

abstract contract Cloak {
    error NotAuthorized();
    error WrongFrom();
    error InvalidRecipient();
    error UnsafeRecipient();
    error AlreadyMinted();
    error NotMinted();
    error InsufficientDeposit();
    error WrongPhase();
    error InvalidHash();
    error InsufficientPrice();
    error InsufficientValue();
    error InvalidAction();

    event Commit(address indexed from);
    event Reveal(address indexed from, uint256 appraisal);
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed spender, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    string public name;
    string public symbol;

    function tokenURI(uint256 id) public view virtual returns (string memory);

    uint256 public immutable depositAmount;
    uint256 public immutable minPrice;
    uint256 public immutable commitStart;
    uint256 public immutable revealStart;
    uint256 public immutable mintStart;
    address public immutable depositToken;
    uint256 public immutable flex;

    uint256 public constant OUTLIER_FLEX = 5;

    uint256 public rollingVariance;
    uint256 public count;
    uint256 public resultPrice;
    uint256 public totalSupply;

    mapping(address => bytes32) public commits;
    mapping(address => uint256) public reveals;
    mapping(address => uint256) public balanceOf;
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public getApproved;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    constructor(
        string memory _name,
        string memory _symbol,
        uint256 _depositAmount,
        uint256 _minPrice,
        uint256 _commitStart,
        uint256 _revealStart,
        uint256 _mintStart,
        address _depositToken,
        uint256 _flex
    ) {
        name = _name;
        symbol = _symbol;
        depositAmount = _depositAmount;
        minPrice = _minPrice;
        commitStart = _commitStart;
        revealStart = _revealStart;
        mintStart = _mintStart;
        depositToken = _depositToken;
        flex = _flex;
    }

    function commit(bytes32 commitment) external payable {
        if (block.timestamp < commitStart || block.timestamp >= revealStart) revert WrongPhase();

        if (depositToken == address(0)) {
            if (msg.value < depositAmount) revert InsufficientDeposit();
        } else {
            IERC20(depositToken).transferFrom(msg.sender, address(this), depositAmount);
        }

        commits[msg.sender] = commitment;
        emit Commit(msg.sender);
    }

    function reveal(uint256 appraisal, bytes32 blindingFactor) external {
        if (block.timestamp < revealStart || block.timestamp >= mintStart) revert WrongPhase();
        if (keccak256(abi.encodePacked(msg.sender, appraisal, blindingFactor)) != commits[msg.sender]) {
            revert InvalidHash();
        }

        delete commits[msg.sender];
        reveals[msg.sender] = appraisal;

        if (count == 0) {
            resultPrice = appraisal;
        } else {
            uint256 newMean = (count * resultPrice + appraisal) / (count + 1);
            uint256 meanDiff = resultPrice > newMean ? resultPrice - newMean : newMean - resultPrice;
            uint256 appraisalDiff = appraisal > newMean ? appraisal - newMean : newMean - appraisal;
            rollingVariance =
                (count * meanDiff * meanDiff + count * rollingVariance + appraisalDiff * appraisalDiff) /
                (count + 1);
            resultPrice = newMean;
        }

        count += 1;
        emit Reveal(msg.sender, appraisal);
    }

    function mint() external payable {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) revert InvalidAction();

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 band = flex * stdDev;
        if (
            appraisal < (resultPrice > band ? resultPrice - band : 0) ||
            appraisal > resultPrice + band
        ) revert InsufficientPrice();

        uint256 finalValue = resultPrice < minPrice ? minPrice : resultPrice;
        if (depositToken == address(0)) {
            if (msg.value < finalValue) revert InsufficientValue();
            (bool sent,) = msg.sender.call{value: depositAmount}("");
            require(sent);
        } else {
            IERC20(depositToken).transfer(msg.sender, depositAmount);
        }

        delete reveals[msg.sender];
        _mint(msg.sender, totalSupply);
        totalSupply += 1;
    }

    function forgo() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) revert InvalidAction();

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 diff = appraisal > resultPrice ? appraisal - resultPrice : resultPrice - appraisal;
        uint256 penalty;
        if (stdDev != 0) {
            uint256 band = flex * stdDev;
            if (diff <= band) penalty = (diff / stdDev) * depositAmount / 100;
            penalty += OUTLIER_FLEX * (diff / stdDev) * depositAmount / 100;
        }

        uint256 amountTransfer = depositAmount - penalty;
        delete reveals[msg.sender];
        if (depositToken == address(0)) {
            (bool sent,) = msg.sender.call{value: amountTransfer}("");
            require(sent);
        } else {
            IERC20(depositToken).transfer(msg.sender, amountTransfer);
        }
    }

    function lostReveal() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        if (reveals[msg.sender] != 0 || commits[msg.sender] == bytes32(0)) revert InvalidAction();

        delete commits[msg.sender];
        uint256 lossyDeposit = depositAmount - (depositAmount * 5000 / 10000);
        if (depositToken == address(0)) {
            (bool sent,) = msg.sender.call{value: lossyDeposit}("");
            require(sent);
        } else {
            IERC20(depositToken).transfer(msg.sender, lossyDeposit);
        }
    }

    function canMint() external view returns (bool mintable) {
        uint256 appraisal = reveals[msg.sender];
        uint256 band = flex * FixedPointMathLib.sqrt(rollingVariance);
        return appraisal >= (resultPrice > band ? resultPrice - band : 0) && appraisal <= resultPrice + band;
    }

    function approve(address spender, uint256 id) public virtual {
        address owner = ownerOf[id];
        if (msg.sender != owner && !isApprovedForAll[owner][msg.sender]) revert NotAuthorized();
        getApproved[id] = spender;
        emit Approval(owner, spender, id);
    }

    function setApprovalForAll(address operator, bool approved) public virtual {
        isApprovedForAll[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function transferFrom(address from, address to, uint256 id) public virtual {
        if (ownerOf[id] != from) revert WrongFrom();
        if (to == address(0)) revert InvalidRecipient();
        if (msg.sender != from && msg.sender != getApproved[id] && !isApprovedForAll[from][msg.sender]) {
            revert NotAuthorized();
        }

        balanceOf[from] -= 1;
        balanceOf[to] += 1;
        ownerOf[id] = to;
        delete getApproved[id];
        emit Transfer(from, to, id);
    }

    function safeTransferFrom(address from, address to, uint256 id) public virtual {
        safeTransferFrom(from, to, id, "");
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public virtual {
        transferFrom(from, to, id);
        if (to.code.length != 0) {
            try IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, data) returns (bytes4 response) {
                if (response != IERC721TokenReceiver.onERC721Received.selector) revert UnsafeRecipient();
            } catch {
                revert UnsafeRecipient();
            }
        }
    }

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == 0x80ac58cd || interfaceId == 0x5b5e139f;
    }

    function _mint(address to, uint256 id) internal virtual {
        if (to == address(0)) revert InvalidRecipient();
        if (ownerOf[id] != address(0)) revert AlreadyMinted();

        balanceOf[to] += 1;
        ownerOf[id] = to;
        emit Transfer(address(0), to, id);
    }

    function _burn(uint256 id) internal virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) revert NotMinted();

        balanceOf[owner] -= 1;
        delete ownerOf[id];
        delete getApproved[id];
        emit Transfer(owner, address(0), id);
    }

    function _safeMint(address to, uint256 id) internal virtual {
        _safeMint(to, id, "");
    }

    function _safeMint(address to, uint256 id, bytes memory data) internal virtual {
        _mint(to, id);
        if (to.code.length != 0) {
            try IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, data) returns (bytes4 response) {
                if (response != IERC721TokenReceiver.onERC721Received.selector) revert UnsafeRecipient();
            } catch {
                revert UnsafeRecipient();
            }
        }
    }
}
