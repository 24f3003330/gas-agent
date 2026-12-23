// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity >=0.8.0;

import {IERC20} from "./interfaces/IERC20.sol";
import {IERC721TokenReceiver} from "./interfaces/IERC721TokenReceiver.sol";

import {FixedPointMathLib} from "@solmate/utils/FixedPointMathLib.sol";

/// @title Cloak
/// @author andreas <andreas@nascent.xyz>
/// @dev Extensible ERC721 Implementation with a Built-in Commit-Reveal Scheme.
abstract contract Cloak {
    ///////////////////////////////////////////////////////////////////////////////
    ///                               CUSTOM ERRORS                             ///
    ///////////////////////////////////////////////////////////////////////////////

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

    ///////////////////////////////////////////////////////////////////////////////
    ///                                   EVENTS                                ///
    ///////////////////////////////////////////////////////////////////////////////

    event Commit(address indexed from);
    event Reveal(address indexed from, uint256 appraisal);
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed spender, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    ///////////////////////////////////////////////////////////////////////////////
    ///                                  METADATA                               ///
    ///////////////////////////////////////////////////////////////////////////////

    string public immutable name;
    string public immutable symbol;

    function tokenURI(uint256 id) public view virtual returns (string memory);

    ///////////////////////////////////////////////////////////////////////////////
    ///                                  IMMUTABLES                             ///
    ///////////////////////////////////////////////////////////////////////////////

    uint256 public immutable depositAmount;
    uint256 public immutable minPrice;
    uint256 public immutable commitStart;
    uint256 public immutable revealStart;
    uint256 public immutable mintStart;
    address public immutable depositToken;
    uint256 public immutable flex;

    ///////////////////////////////////////////////////////////////////////////////
    ///                                CUSTOM STORAGE                           ///
    ///////////////////////////////////////////////////////////////////////////////

    uint256 public constant OUTLIER_FLEX = 5;
    uint256 public rollingVariance;
    uint256 public count;
    uint256 public resultPrice;
    uint256 public totalSupply;

    mapping(address => bytes32) public commits;
    mapping(address => uint256) public reveals;

    ///////////////////////////////////////////////////////////////////////////////
    ///                                ERC721 STORAGE                           ///
    ///////////////////////////////////////////////////////////////////////////////

    mapping(address => uint256) public balanceOf;
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public getApproved;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    ///////////////////////////////////////////////////////////////////////////////
    ///                                 CONSTRUCTOR                             ///
    ///////////////////////////////////////////////////////////////////////////////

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

    ///////////////////////////////////////////////////////////////////////////////
    ///                              COMMITMENT LOGIC                           ///
    ///////////////////////////////////////////////////////////////////////////////

    /// @notice Commit is payable to require the deposit amount
    function commit(bytes32 commitment) external payable {
        if (depositToken == address(0) && msg.value < depositAmount) revert InsufficientDeposit();
        if (block.timestamp < commitStart || block.timestamp >= revealStart) revert WrongPhase();

        if (depositToken != address(0)) {
            IERC20(depositToken).transferFrom(msg.sender, address(this), depositAmount);
        }

        commits[msg.sender] = commitment;
        emit Commit(msg.sender);
    }

    /// @notice Revealing a commitment
    function reveal(uint256 appraisal, bytes32 blindingFactor) external {
        if (block.timestamp < revealStart || block.timestamp >= mintStart) revert WrongPhase();

        bytes32 senderCommit = commits[msg.sender];
        bytes32 calculatedCommit = keccak256(abi.encodePacked(msg.sender, appraisal, blindingFactor));
        if (senderCommit != calculatedCommit) revert InvalidHash();

        delete commits[msg.sender];
        reveals[msg.sender] = appraisal;

        if (count == 0) {
            resultPrice = appraisal;
        } else {
            uint256 oldMean = resultPrice;
            uint256 newMean = (count * oldMean + appraisal) / (count + 1);

            uint256 diffMean = oldMean > newMean ? oldMean - newMean : newMean - oldMean;
            uint256 deviationUpdate = count * (diffMean ** 2);
            uint256 carryTerm = count * rollingVariance;
            uint256 meanUpdate = appraisal > newMean ? appraisal - newMean : newMean - appraisal;
            uint256 updateTerm = meanUpdate ** 2;

            rollingVariance = (deviationUpdate + carryTerm + updateTerm) / (count + 1);
            resultPrice = newMean;
        }

        unchecked { ++count; }
        emit Reveal(msg.sender, appraisal);
    }

    ///////////////////////////////////////////////////////////////////////////////
    ///                                 MINT LOGIC                              ///
    ///////////////////////////////////////////////////////////////////////////////

    /// @notice Enables Minting During the Minting Phase
    function mint() external payable {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();

        uint256 finalValue = resultPrice < minPrice ? minPrice : resultPrice;

        if (depositToken == address(0)) {
            if (msg.value < finalValue) revert InsufficientValue();
        } else {
            IERC20(depositToken).transferFrom(msg.sender, address(this), finalValue);
        }

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        if (
            senderAppraisal < (resultPrice - flex * stdDev) ||
            senderAppraisal > (resultPrice + flex * stdDev)
        ) revert InsufficientPrice();

        delete reveals[msg.sender];

        if (depositToken == address(0)) {
            (bool ok, ) = msg.sender.call{value: depositAmount}("");
            if (!ok) revert(); // propagate failure
        } else {
            IERC20(depositToken).transfer(msg.sender, depositAmount);
        }

        unchecked { _mint(msg.sender, totalSupply++); }
    }

    /// @notice Forgos a mint
    /// @notice A penalty is assumed if the user's sealed bid was within the minting threshold
    function forgo() external {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 lossPenalty = 0;

        if (stdDev != 0) {
            uint256 diff = senderAppraisal > resultPrice ? senderAppraisal - resultPrice : resultPrice - senderAppraisal;
            uint256 ratio = diff / stdDev; // integer division

            // base penalty (within band)
            if (senderAppraisal >= (resultPrice - flex * stdDev) && senderAppraisal <= (resultPrice + flex * stdDev)) {
                lossPenalty = (ratio * depositAmount) / 100;
            }

            // outlier penalty always applied when stdDev != 0
            lossPenalty += (OUTLIER_FLEX * ratio * depositAmount) / 100;
        }

        uint256 amountTransfer = depositAmount - lossPenalty; // underflow allowed per original logic

        delete reveals[msg.sender];

        if (depositToken == address(0)) {
            (bool ok, ) = msg.sender.call{value: amountTransfer}("");
            if (!ok) revert();
        } else {
            IERC20(depositToken).transfer(msg.sender, amountTransfer);
        }
    }

    /// @notice Allows a user to withdraw their deposit on reveal elusion
    function lostReveal() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        if (reveals[msg.sender] != 0 || commits[msg.sender] == 0) revert InvalidAction();

        delete commits[msg.sender];

        uint256 lossyDeposit = depositAmount / 2; // 50% of deposit

        if (depositToken == address(0)) {
            (bool ok, ) = msg.sender.call{value: lossyDeposit}("");
            if (!ok) revert();
        } else {
            IERC20(depositToken).transfer(msg.sender, lossyDeposit);
        }
    }

    /// @notice Allows a user to view if they can mint
    function canMint() external view returns (bool mintable) {
        uint256 senderAppraisal = reveals[msg.sender];
        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        mintable = senderAppraisal >= (resultPrice - flex * stdDev) && senderAppraisal <= (resultPrice + flex * stdDev);
    }

    ///////////////////////////////////////////////////////////////////////////////
    ///                                ERC721 LOGIC                             ///
    ///////////////////////////////////////////////////////////////////////////////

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
        if (msg.sender != from && msg.sender != getApproved[id] && !isApprovedForAll[from][msg.sender]) revert NotAuthorized();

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
        if (to.code.length != 0 && IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, "") != IERC721TokenReceiver.onERC721Received.selector) {
            revert UnsafeRecipient();
        }
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public virtual {
        transferFrom(from, to, id);
        if (to.code.length != 0 && IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, data) != IERC721TokenReceiver.onERC721Received.selector) {
            revert UnsafeRecipient();
        }
    }

    ///////////////////////////////////////////////////////////////////////////////
    ///                                ERC165 LOGIC                             ///
    ///////////////////////////////////////////////////////////////////////////////

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return
            interfaceId == 0x01ffc9a7 || // ERC165
            interfaceId == 0x80ac58cd || // ERC721
            interfaceId == 0x5b5e139f;   // ERC721Metadata
    }

    ///////////////////////////////////////////////////////////////////////////////
    ///                               INTERNAL LOGIC                            ///
    ///////////////////////////////////////////////////////////////////////////////

    function _mint(address to, uint256 id) internal virtual {
        if (to == address(0)) revert InvalidRecipient();
        if (ownerOf[id] != address(0)) revert AlreadyMinted();

        unchecked { balanceOf[to]++; }
        ownerOf[id] = to;
        emit Transfer(address(0), to, id);
    }

    function _burn(uint256 id) internal virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) revert NotMinted();

        unchecked { balanceOf[owner]--; }
        delete ownerOf[id];
        delete getApproved[id];
        emit Transfer(owner, address(0), id);
    }

    ///////////////////////////////////////////////////////////////////////////////
    ///                            INTERNAL SAFE LOGIC                          ///
    ///////////////////////////////////////////////////////////////////////////////

    function _safeMint(address to, uint256 id) internal virtual {
        _mint(to, id);
        if (to.code.length != 0 && IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, "") != IERC721TokenReceiver.onERC721Received.selector) {
            revert UnsafeRecipient();
        }
    }

    function _safeMint(address to, uint256 id, bytes memory data) internal virtual {
        _mint(to, id);
        if (to.code.length != 0 && IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, data) != IERC721TokenReceiver.onERC721Received.selector) {
            revert UnsafeRecipient();
        }
    }
}
