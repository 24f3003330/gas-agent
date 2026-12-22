// SPDX-License-Identifier: MIT
pragma solidity >=0.8.0;

import {IERC20} from "./interfaces/IERC20.sol";
import {IERC721TokenReceiver} from "./interfaces/IERC721TokenReceiver.sol";
import {FixedPointMathLib} from "@solmate/utils/FixedPointMathLib.sol";

/// @title Cloak
/// @notice Abstract ERC721 with a commit-reveal scheme that determines mint eligibility and pricing.
abstract contract Cloak {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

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

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    event Commit(address indexed from);
    event Reveal(address indexed from, uint256 appraisal);
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed spender, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    /*//////////////////////////////////////////////////////////////
                                METADATA
    //////////////////////////////////////////////////////////////*/

    string public name;
    string public symbol;

    function tokenURI(uint256 id) public view virtual returns (string memory);

    /*//////////////////////////////////////////////////////////////
                              CONFIGURATION
    //////////////////////////////////////////////////////////////*/

    /// @notice Deposit required to commit.
    uint256 public immutable depositAmount;
    /// @notice Price floor for minting.
    uint256 public immutable minPrice;
    /// @notice Start of the commit phase.
    uint256 public immutable commitStart;
    /// @notice Start of the reveal phase and end of the commit phase.
    uint256 public immutable revealStart;
    /// @notice Start of the mint phase and end of the reveal phase.
    uint256 public immutable mintStart;
    /// @notice ERC20 used for deposits, or the zero address for native currency.
    address public immutable depositToken;
    /// @notice Number of standard deviations on each side of the mean that may mint.
    uint256 public immutable flex;
    /// @notice Multiplier for the outlier penalty.
    uint256 public constant OUTLIER_FLEX = 5;

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    /// @notice Rolling variance of revealed appraisals.
    uint256 public rollingVariance;
    /// @notice Number of reveals processed.
    uint256 public count;
    /// @notice Rolling mean of revealed appraisals.
    uint256 public resultPrice;
    /// @notice Number of tokens minted.
    uint256 public totalSupply;

    mapping(address => bytes32) public commits;
    mapping(address => uint256) public reveals;

    mapping(address => uint256) public balanceOf;
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public getApproved;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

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

    /*//////////////////////////////////////////////////////////////
                               COMMIT LOGIC
    //////////////////////////////////////////////////////////////*/

    /// @notice Commits to a hidden appraisal and pays the deposit.
    /// @param commitment keccak256(abi.encodePacked(sender, appraisal, blindingFactor)).
    function commit(bytes32 commitment) external payable {
        if (depositToken == address(0) && msg.value < depositAmount) revert InsufficientDeposit();
        if (block.timestamp < commitStart || block.timestamp >= revealStart) revert WrongPhase();

        commits[msg.sender] = commitment;
        emit Commit(msg.sender);

        if (depositToken != address(0)) {
            _callToken(
                abi.encodeWithSelector(IERC20.transferFrom.selector, msg.sender, address(this), depositAmount)
            );
        }
    }

    /// @notice Reveals a committed appraisal and folds it into the rolling statistics.
    function reveal(uint256 appraisal, bytes32 blindingFactor) external {
        if (block.timestamp < revealStart || block.timestamp >= mintStart) revert WrongPhase();
        if (commits[msg.sender] != keccak256(abi.encodePacked(msg.sender, appraisal, blindingFactor))) {
            revert InvalidHash();
        }

        delete commits[msg.sender];
        reveals[msg.sender] = appraisal;

        uint256 n = count;
        if (n == 0) {
            resultPrice = appraisal;
        } else {
            uint256 oldMean = resultPrice;
            uint256 newMean = (n * oldMean + appraisal) / (n + 1);
            uint256 meanShift = _absDiff(oldMean, newMean);
            uint256 deviation = _absDiff(appraisal, newMean);

            rollingVariance = (n * meanShift * meanShift + n * rollingVariance + deviation * deviation) / (n + 1);
            resultPrice = newMean;
        }
        count = n + 1;

        emit Reveal(msg.sender, appraisal);
    }

    /*//////////////////////////////////////////////////////////////
                                MINT LOGIC
    //////////////////////////////////////////////////////////////*/

    /// @notice Mints a token if the sender's appraisal is within the price band, returning the deposit.
    function mint() external payable {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 finalValue = resultPrice < minPrice ? minPrice : resultPrice;
        if (depositToken == address(0) && msg.value < finalValue) revert InsufficientValue();

        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();
        if (!_isWithinBand(senderAppraisal, FixedPointMathLib.sqrt(rollingVariance))) revert InsufficientPrice();

        delete reveals[msg.sender];
        _mint(msg.sender, totalSupply++);
        _sendDeposit(msg.sender, depositAmount);
    }

    /// @notice Gives up the right to mint and reclaims the deposit less a penalty.
    /// @dev Reverts on underflow if the penalty exceeds the deposit.
    function forgo() external {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 lossPenalty;
        if (stdDev != 0) {
            uint256 deviations = _absDiff(senderAppraisal, resultPrice) / stdDev;
            if (_isWithinBand(senderAppraisal, stdDev)) {
                lossPenalty = (deviations * depositAmount) / 100;
            }
            lossPenalty += (OUTLIER_FLEX * deviations * depositAmount) / 100;
        }
        uint256 amountTransfer = depositAmount - lossPenalty;

        delete reveals[msg.sender];
        _sendDeposit(msg.sender, amountTransfer);
    }

    /// @notice Reclaims half of the deposit for a commitment that was never revealed.
    function lostReveal() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        if (reveals[msg.sender] != 0 || commits[msg.sender] == bytes32(0)) revert InvalidAction();

        delete commits[msg.sender];
        _sendDeposit(msg.sender, depositAmount - (depositAmount * 5000) / 10000);
    }

    /// @notice Whether the sender's revealed appraisal is within the price band.
    function canMint() external view returns (bool mintable) {
        mintable = _isWithinBand(reveals[msg.sender], FixedPointMathLib.sqrt(rollingVariance));
    }

    /*//////////////////////////////////////////////////////////////
                               ERC721 LOGIC
    //////////////////////////////////////////////////////////////*/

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

    function transferFrom(
        address from,
        address to,
        uint256 id
    ) public virtual {
        if (from != ownerOf[id]) revert WrongFrom();
        if (to == address(0)) revert InvalidRecipient();
        if (msg.sender != from && msg.sender != getApproved[id] && !isApprovedForAll[from][msg.sender]) {
            revert NotAuthorized();
        }

        balanceOf[from]--;
        balanceOf[to]++;
        ownerOf[id] = to;
        delete getApproved[id];

        emit Transfer(from, to, id);
    }

    function safeTransferFrom(
        address from,
        address to,
        uint256 id
    ) public virtual {
        transferFrom(from, to, id);
        _checkReceiver(from, to, id, "");
    }

    function safeTransferFrom(
        address from,
        address to,
        uint256 id,
        bytes memory data
    ) public virtual {
        transferFrom(from, to, id);
        _checkReceiver(from, to, id, data);
    }

    /*//////////////////////////////////////////////////////////////
                               ERC165 LOGIC
    //////////////////////////////////////////////////////////////*/

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return
            interfaceId == 0x01ffc9a7 || // ERC165
            interfaceId == 0x80ac58cd || // ERC721
            interfaceId == 0x5b5e139f; // ERC721Metadata
    }

    /*//////////////////////////////////////////////////////////////
                             MINT/BURN LOGIC
    //////////////////////////////////////////////////////////////*/

    function _mint(address to, uint256 id) internal virtual {
        if (to == address(0)) revert InvalidRecipient();
        if (ownerOf[id] != address(0)) revert AlreadyMinted();

        balanceOf[to]++;
        ownerOf[id] = to;

        emit Transfer(address(0), to, id);
    }

    function _burn(uint256 id) internal virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) revert NotMinted();

        balanceOf[owner]--;
        delete ownerOf[id];
        delete getApproved[id];

        emit Transfer(owner, address(0), id);
    }

    function _safeMint(address to, uint256 id) internal virtual {
        _mint(to, id);
        _checkReceiver(address(0), to, id, "");
    }

    function _safeMint(
        address to,
        uint256 id,
        bytes memory data
    ) internal virtual {
        _mint(to, id);
        _checkReceiver(address(0), to, id, data);
    }

    /*//////////////////////////////////////////////////////////////
                             PRIVATE HELPERS
    //////////////////////////////////////////////////////////////*/

    /// @dev Reverts if `to` is a contract that does not accept the token.
    function _checkReceiver(
        address from,
        address to,
        uint256 id,
        bytes memory data
    ) private {
        if (
            to.code.length != 0 &&
            IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, data) !=
            IERC721TokenReceiver.onERC721Received.selector
        ) revert UnsafeRecipient();
    }

    /// @dev Whether `appraisal` lies within `flex` standard deviations of the mean.
    /// The lower bound saturates at zero.
    function _isWithinBand(uint256 appraisal, uint256 stdDev) private view returns (bool) {
        uint256 mean = resultPrice;
        uint256 width = flex * stdDev;
        uint256 lower = mean > width ? mean - width : 0;
        return appraisal >= lower && appraisal <= mean + width;
    }

    /// @dev Returns `amount` of the deposit currency to `to`.
    function _sendDeposit(address to, uint256 amount) private {
        if (depositToken == address(0)) {
            (bool success, ) = to.call{value: amount}("");
            if (!success) revert InvalidRecipient();
        } else {
            _callToken(abi.encodeWithSelector(IERC20.transfer.selector, to, amount));
        }
    }

    /// @dev Calls the deposit token, accepting tokens that return no value.
    /// Bubbles up the token's revert data and rejects a `false` return.
    function _callToken(bytes memory payload) private {
        (bool success, bytes memory result) = depositToken.call(payload);
        if (!success) {
            assembly {
                revert(add(result, 32), mload(result))
            }
        }
        bool accepted = result.length == 0 ? depositToken.code.length != 0 : abi.decode(result, (bool));
        if (!accepted) revert InsufficientDeposit();
    }

    function _absDiff(uint256 a, uint256 b) private pure returns (uint256) {
        return a > b ? a - b : b - a;
    }
}
