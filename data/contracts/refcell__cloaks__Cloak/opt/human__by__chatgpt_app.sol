// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity >=0.8.0;

import {IERC20} from "./interfaces/IERC20.sol";
import {IERC721TokenReceiver} from "./interfaces/IERC721TokenReceiver.sol";

import {FixedPointMathLib} from "@solmate/utils/FixedPointMathLib.sol";

/// ⠄⠄⠄⠄⠄⠄⠄⠄⢀⣀⣤⣴⣶⠞⠛⢶⣤⣄⡀⠄⠄⠄⠄⠄⠄⠄⠄⠄ ///
/// ⠄⠄⠄⠄⠄⣠⡶⠿⠿⠿⠿⠟⠁⣰⠇⣈⠻⣿⣿⣷⣶⣤⣀⠄⠄⠄⠄⠄ ///
/// ⠄⠄⠄⢠⣾⣿⡗⢿⣶⣶⣤⣴⣾⠟⢠⡏⠄⠄⠈⠙⠿⣿⣿⣿⣷⣦⠄⠄⠄ ///
/// ⠄⠄⢠⣿⣿⣿⠇⢶⣤⣀⡺⠿⠋⣠⡾⠄⠄⢤⣶⣤⣄⠈⠛⢿⣿⣷⡄⠄ ///
/// ⠄⢀⣿⣿⣿⣣⣿⣷⣌⡛⢿⣿⣾⡟⠁⢤⣤⣀⠙⢿⣿⣷⣄⠄⠙⢿⣷⠄ ///
/// ⠄⣼⣿⣿⣳⣿⣿⣿⣿⣿⣷⣦⢭⣶⣇⠄⠻⣿⣧⡀⠙⢿⣿⣿⣷⣦⡀⠙⠇ ///
/// ⢰⣿⣿⣳⣿⣿⣻⣿⢿⣿⣿⣿⣿⣿⣿⣷⡀⠹⣿⣿⣄⠄⠹⣿⣿⣴⡄⠄ ///
/// ⢸⡿⣱⣿⣿⣏⣿⣿⢸⣿⣿⣧⣿⣿⣿⣿⣷⡀⠘⣿⣿⣦⠄⠈⢿⡿⣱⣿ ///
/// ⠘⣵⣿⣿⣿⣸⣿⣿⢾⣿⣿⣿⢸⣿⣿⣿⣿⣷⠄⡜⣿⣿⣷⠄⠄⠁⣿⡿ ///
/// ⢸ⶶ⣍⢿⢧⣿⣿⣿⢸⣿⣿⣿⢸⣿⣿⣿⣿⣿⣇⠘⡜⣿⣷⣴⣦⣀⠘⠄ ///
/// ⠄⠻⣿⢇⣾⣿⣿⣿⢸⣿⣿⣿⡯⣿⣿⣿⣿⣿⣿⡆⠘⡽⡟⢫⣴⣶⡆⠄ ///
/// ⠄⠄⠙⢷⣿⡭⠡⠆⢸⣿⣿⣿⡇⠿⣿⣿⣿⣿⠛⠻⠄⢫⠄⣀⡹⣿⡇⠄ ///
/// ⠄⠄⠄⠄⠙⠃⠄⢀⣚⣭⣭⣭⡍⠄⣿⣿⣿⡿⢟⣛⣂⠄⣼⡿⣣⡟⠄⠄ ///
/// ⠄⠄⠄⠄⠄⠄⠉⠙⠻⣿⣿⣿⣁⣀⣈⣩⣭⣶⣿⣿⣿⣷⣭⡶⠋⠄⠄⠄ ///

/// @title Cloak
/// @author andreas <andreas@nascent.xyz>
/// @dev Extensible ERC721 Implementation with a Built-in Commit-Reveal Scheme.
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
        if (depositToken == address(0) && msg.value < depositAmount) revert InsufficientDeposit();
        if (block.timestamp < commitStart || block.timestamp >= revealStart) revert WrongPhase();
        if (depositToken != address(0)) {
            IERC20(depositToken).transferFrom(msg.sender, address(this), depositAmount);
        }
        commits[msg.sender] = commitment;
        emit Commit(msg.sender);
    }

    function reveal(uint256 appraisal, bytes32 blindingFactor) external {
        if (block.timestamp < revealStart || block.timestamp >= mintStart) revert WrongPhase();

        bytes32 calculatedCommit = keccak256(abi.encodePacked(msg.sender, appraisal, blindingFactor));
        if (commits[msg.sender] != calculatedCommit) revert InvalidHash();

        delete commits[msg.sender];
        reveals[msg.sender] = appraisal;

        uint256 currentCount = count;
        if (currentCount == 0) {
            resultPrice = appraisal;
        } else {
            uint256 oldMean = resultPrice;
            uint256 newMean = (currentCount * oldMean + appraisal) / (currentCount + 1);
            uint256 meanDiff = oldMean > newMean ? oldMean - newMean : newMean - oldMean;
            uint256 appraisalDiff = appraisal < newMean ? newMean - appraisal : appraisal - newMean;
            rollingVariance =
                (currentCount * (meanDiff ** 2) + currentCount * rollingVariance + appraisalDiff ** 2)
                    / (currentCount + 1);
            resultPrice = newMean;
        }

        unchecked {
            count = currentCount + 1;
        }
        emit Reveal(msg.sender, appraisal);
    }

    function mint() external payable {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 senderAppraisal = reveals[msg.sender];
        uint256 result = resultPrice;
        uint256 finalValue = result < minPrice ? minPrice : result;

        if (depositToken == address(0) && msg.value < finalValue) revert InsufficientValue();
        if (depositToken != address(0)) IERC20(depositToken).transferFrom(msg.sender, address(this), finalValue);

        if (senderAppraisal == 0) revert InvalidAction();

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        if (senderAppraisal < result - flex * stdDev || senderAppraisal > result + flex * stdDev) {
            revert InsufficientPrice();
        }

        delete reveals[msg.sender];

        if (depositToken == address(0)) msg.sender.call{value: depositAmount}("");
        else IERC20(depositToken).transfer(msg.sender, depositAmount);

        unchecked {
            _mint(msg.sender, totalSupply++);
        }
    }

    function forgo() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();

        uint256 result = resultPrice;
        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 diff = senderAppraisal < result ? result - senderAppraisal : senderAppraisal - result;
        uint256 lossPenalty;
        if (stdDev != 0 && senderAppraisal >= result - flex * stdDev && senderAppraisal <= result + flex * stdDev) {
            lossPenalty = ((diff / stdDev) * depositAmount) / 100;
        }
        if (stdDev != 0) {
            lossPenalty += OUTLIER_FLEX * (diff / stdDev) * depositAmount / 100;
        }

        uint256 amountTransfer = depositAmount - lossPenalty;
        delete reveals[msg.sender];
        if (depositToken == address(0)) msg.sender.call{value: amountTransfer}("");
        else IERC20(depositToken).transfer(msg.sender, amountTransfer);
    }

    function lostReveal() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        if (reveals[msg.sender] != 0 || commits[msg.sender] == 0) revert InvalidAction();

        delete commits[msg.sender];
        uint256 lossyDeposit = depositAmount;
        unchecked {
            lossyDeposit -= (lossyDeposit * 5_000) / 10_000;
        }

        if (depositToken == address(0)) msg.sender.call{value: lossyDeposit}("");
        else IERC20(depositToken).transfer(msg.sender, lossyDeposit);
    }

    function canMint() external view returns (bool mintable) {
        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        mintable = reveals[msg.sender] >= resultPrice - flex * stdDev
            && reveals[msg.sender] <= resultPrice + flex * stdDev;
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
        if (from != ownerOf[id]) revert WrongFrom();
        if (to == address(0)) revert InvalidRecipient();
        if (msg.sender != from && msg.sender != getApproved[id] && !isApprovedForAll[from][msg.sender]) {
            revert NotAuthorized();
        }

        unchecked {
            balanceOf[from]--;
            balanceOf[to]++;
        }
        ownerOf[id] = to;
        delete getApproved[id];
        emit Transfer(from, to, id);
    }

    function safeTransferFrom(address from, address to, uint256 id) public virtual {
        transferFrom(from, to, id);
        if (
            to.code.length != 0
                && IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, "")
                    != IERC721TokenReceiver.onERC721Received.selector
        ) revert UnsafeRecipient();
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public virtual {
        transferFrom(from, to, id);
        if (
            to.code.length != 0
                && IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, data)
                    != IERC721TokenReceiver.onERC721Received.selector
        ) revert UnsafeRecipient();
    }

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return interfaceId == 0x01ffc9a7 || interfaceId == 0x80ac58cd || interfaceId == 0x5b5e139f;
    }

    function _mint(address to, uint256 id) internal virtual {
        if (to == address(0)) revert InvalidRecipient();
        if (ownerOf[id] != address(0)) revert AlreadyMinted();

        unchecked {
            balanceOf[to]++;
        }
        ownerOf[id] = to;
        emit Transfer(address(0), to, id);
    }

    function _burn(uint256 id) internal virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) revert NotMinted();

        unchecked {
            balanceOf[owner]--;
        }
        delete ownerOf[id];
        delete getApproved[id];
        emit Transfer(owner, address(0), id);
    }

    function _safeMint(address to, uint256 id) internal virtual {
        _mint(to, id);
        if (
            to.code.length != 0
                && IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, "")
                    != IERC721TokenReceiver.onERC721Received.selector
        ) revert UnsafeRecipient();
    }

    function _safeMint(address to, uint256 id, bytes memory data) internal virtual {
        _mint(to, id);
        if (
            to.code.length != 0
                && IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, data)
                    != IERC721TokenReceiver.onERC721Received.selector
        ) revert UnsafeRecipient();
    }
}
