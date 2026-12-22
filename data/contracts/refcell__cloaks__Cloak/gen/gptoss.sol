pragma solidity >=0.8.0;

import {IERC20} from "./interfaces/IERC20.sol";
import {IERC721TokenReceiver} from "./interfaces/IERC721TokenReceiver.sol";
import {FixedPointMathLib} from "@solmate/utils/FixedPointMathLib.sol";

abstract contract Cloak {
    // Errors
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

    // Events
    event Commit(address indexed from);
    event Reveal(address indexed from, uint256 appraisal);
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed spender, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);

    // Metadata
    string public name;
    string public symbol;

    // ERC721 Metadata
    function tokenURI(uint256 id) public view virtual returns (string memory);

    // Immutable configuration
    uint256 public immutable depositAmount;
    uint256 public immutable minPrice;
    uint256 public immutable commitStart;
    uint256 public immutable revealStart;
    uint256 public immutable mintStart;
    address public immutable depositToken;
    uint256 public immutable flex;

    // Constants
    uint256 public constant OUTLIER_FLEX = 5;

    // Statistics
    uint256 public rollingVariance;
    uint256 public count;
    uint256 public resultPrice;
    uint256 public totalSupply;

    // Commit‑Reveal mappings
    mapping(address => bytes32) public commits;
    mapping(address => uint256) public reveals;

    // ERC721 state
    mapping(address => uint256) public balanceOf;
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public getApproved;
    mapping(address => mapping(address => bool)) public isApprovedForAll;

    // Constructor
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

    // -------------------------------------------------------------------------
    // Commit‑Reveal Core
    // -------------------------------------------------------------------------

    function commit(bytes32 commitment) external payable {
        if (block.timestamp < commitStart || block.timestamp >= revealStart) revert WrongPhase();

        if (depositToken == address(0)) {
            if (msg.value < depositAmount) revert InsufficientDeposit();
        } else {
            if (msg.value != 0) revert InsufficientDeposit(); // no native value allowed when using ERC20
            bool ok = IERC20(depositToken).transferFrom(msg.sender, address(this), depositAmount);
            if (!ok) revert InsufficientDeposit();
        }

        commits[msg.sender] = commitment;
        emit Commit(msg.sender);
    }

    function reveal(uint256 appraisal, bytes32 blindingFactor) external {
        if (block.timestamp < revealStart || block.timestamp >= mintStart) revert WrongPhase();

        bytes32 stored = commits[msg.sender];
        if (stored == bytes32(0)) revert InvalidHash();

        if (keccak256(abi.encodePacked(msg.sender, appraisal, blindingFactor)) != stored) revert InvalidHash();

        delete commits[msg.sender];
        reveals[msg.sender] = appraisal;

        // Update statistics
        if (count == 0) {
            resultPrice = appraisal;
            rollingVariance = 0;
            count = 1;
        } else {
            uint256 oldMean = resultPrice;
            uint256 oldVar = rollingVariance;
            uint256 newCount = count + 1;

            uint256 newMean = (count * oldMean + appraisal) / newCount;

            uint256 diffOldMean = oldMean > newMean ? oldMean - newMean : newMean - oldMean;
            uint256 deviationUpdate = count * diffOldMean * diffOldMean;

            uint256 diffNew = appraisal > newMean ? appraisal - newMean : newMean - appraisal;
            uint256 updateTerm = diffNew * diffNew;

            uint256 newVar = (deviationUpdate + count * oldVar + updateTerm) / newCount;

            resultPrice = newMean;
            rollingVariance = newVar;
            count = newCount;
        }

        emit Reveal(msg.sender, appraisal);
    }

    // -------------------------------------------------------------------------
    // Minting Logic
    // -------------------------------------------------------------------------

    function mint() external payable {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) revert InvalidAction();

        uint256 finalValue = resultPrice < minPrice ? minPrice : resultPrice;

        if (depositToken == address(0)) {
            if (msg.value < finalValue) revert InsufficientValue();
        } else {
            if (msg.value != 0) revert InsufficientValue();
            // No ERC20 payment required for mint; deposit already held.
        }

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 lower = resultPrice > flex * stdDev ? resultPrice - flex * stdDev : 0;
        uint256 upper = resultPrice + flex * stdDev;

        if (appraisal < lower || appraisal > upper) revert InsufficientPrice();

        // Return deposit
        delete reveals[msg.sender];
        _returnDeposit(depositAmount);

        // Mint token
        uint256 tokenId = totalSupply;
        _mint(msg.sender, tokenId);
        totalSupply = tokenId + 1;
    }

    function forgo() external {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) revert InvalidAction();

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 diff = appraisal > resultPrice ? appraisal - resultPrice : resultPrice - appraisal;

        uint256 basePenalty = 0;
        uint256 outlierPenalty = 0;

        if (stdDev != 0) {
            // Within band check
            uint256 lower = resultPrice > flex * stdDev ? resultPrice - flex * stdDev : 0;
            uint256 upper = resultPrice + flex * stdDev;
            if (appraisal >= lower && appraisal <= upper) {
                basePenalty = (diff * depositAmount) / stdDev / 100;
            }
            outlierPenalty = (OUTLIER_FLEX * diff * depositAmount) / stdDev / 100;
        }

        uint256 totalPenalty = basePenalty + outlierPenalty;
        uint256 amountTransfer = depositAmount - totalPenalty; // will revert on underflow if penalty > deposit

        delete reveals[msg.sender];
        _returnDeposit(amountTransfer);
    }

    function lostReveal() external {
        if (block.timestamp < mintStart) revert WrongPhase();

        if (reveals[msg.sender] != 0 || commits[msg.sender] == 0) revert InvalidAction();

        delete commits[msg.sender];

        uint256 lossyDeposit = depositAmount - (depositAmount * 5000 / 10000); // 50% returned
        _returnDeposit(lossyDeposit);
    }

    function canMint() external view returns (bool mintable) {
        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) return false;

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 lower = resultPrice > flex * stdDev ? resultPrice - flex * stdDev : 0;
        uint256 upper = resultPrice + flex * stdDev;

        return appraisal >= lower && appraisal <= upper;
    }

    // -------------------------------------------------------------------------
    // ERC721 Core
    // -------------------------------------------------------------------------

    function approve(address spender, uint256 id) public virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) revert NotMinted();
        if (msg.sender != owner && !isApprovedForAll[owner][msg.sender]) revert NotAuthorized();

        getApproved[id] = spender;
        emit Approval(owner, spender, id);
    }

    function setApprovalForAll(address operator, bool approved) public virtual {
        isApprovedForAll[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function transferFrom(address from, address to, uint256 id) public virtual {
        address owner = ownerOf[id];
        if (owner != from) revert WrongFrom();
        if (to == address(0)) revert InvalidRecipient();

        if (
            msg.sender != from &&
            msg.sender != getApproved[id] &&
            !isApprovedForAll[from][msg.sender]
        ) revert NotAuthorized();

        // Clear approvals
        delete getApproved[id];

        // Update balances and ownership
        unchecked {
            balanceOf[from] -= 1;
            balanceOf[to] += 1;
        }
        ownerOf[id] = to;

        emit Transfer(from, to, id);
    }

    function safeTransferFrom(address from, address to, uint256 id) public virtual {
        safeTransferFrom(from, to, id, "");
    }

    function safeTransferFrom(
        address from,
        address to,
        uint256 id,
        bytes memory data
    ) public virtual {
        transferFrom(from, to, id);

        if (to.code.length != 0) {
            bytes4 retval = IERC721TokenReceiver(to).onERC721Received(
                msg.sender,
                from,
                id,
                data
            );
            if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                revert UnsafeRecipient();
            }
        }
    }

    // -------------------------------------------------------------------------
    // ERC165
    // -------------------------------------------------------------------------

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return
            interfaceId == 0x01ffc9a7 || // ERC165
            interfaceId == 0x80ac58cd || // ERC721
            interfaceId == 0x5b5e139f;   // ERC721Metadata
    }

    // -------------------------------------------------------------------------
    // Internal ERC721 Helpers
    // -------------------------------------------------------------------------

    function _mint(address to, uint256 id) internal virtual {
        if (to == address(0)) revert InvalidRecipient();
        if (ownerOf[id] != address(0)) revert AlreadyMinted();

        unchecked {
            balanceOf[to] += 1;
        }
        ownerOf[id] = to;

        emit Transfer(address(0), to, id);
    }

    function _burn(uint256 id) internal virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) revert NotMinted();

        unchecked {
            balanceOf[owner] -= 1;
        }
        delete ownerOf[id];
        delete getApproved[id];

        emit Transfer(owner, address(0), id);
    }

    function _safeMint(address to, uint256 id) internal virtual {
        _mint(to, id);
        if (to.code.length != 0) {
            bytes4 retval = IERC721TokenReceiver(to).onERC721Received(
                msg.sender,
                address(0),
                id,
                ""
            );
            if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                revert UnsafeRecipient();
            }
        }
    }

    function _safeMint(
        address to,
        uint256 id,
        bytes memory data
    ) internal virtual {
        _mint(to, id);
        if (to.code.length != 0) {
            bytes4 retval = IERC721TokenReceiver(to).onERC721Received(
                msg.sender,
                address(0),
                id,
                data
            );
            if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                revert UnsafeRecipient();
            }
        }
    }

    // -------------------------------------------------------------------------
    // Internal Helpers
    // -------------------------------------------------------------------------

    function _returnDeposit(uint256 amount) internal {
        if (depositToken == address(0)) {
            (bool sent, ) = payable(msg.sender).call{value: amount}("");
            require(sent, "Transfer failed");
        } else {
            bool ok = IERC20(depositToken).transfer(msg.sender, amount);
            require(ok, "ERC20 transfer failed");
        }
    }
}
