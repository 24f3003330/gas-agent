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
        if (block.timestamp < commitStart || block.timestamp >= revealStart) {
            revert WrongPhase();
        }
        if (depositToken == address(0)) {
            if (msg.value < depositAmount) {
                revert InsufficientDeposit();
            }
        } else {
            bool success = IERC20(depositToken).transferFrom(msg.sender, address(this), depositAmount);
            if (!success) {
                revert InsufficientDeposit();
            }
        }
        commits[msg.sender] = commitment;
        emit Commit(msg.sender);
    }

    function reveal(uint256 appraisal, bytes32 blindingFactor) external {
        if (block.timestamp < revealStart || block.timestamp >= mintStart) {
            revert WrongPhase();
        }
        if (commits[msg.sender] != keccak256(abi.encodePacked(msg.sender, appraisal, blindingFactor))) {
            revert InvalidHash();
        }

        delete commits[msg.sender];
        reveals[msg.sender] = appraisal;

        if (count == 0) {
            resultPrice = appraisal;
            rollingVariance = 0;
            count = 1;
        } else {
            uint256 oldMean = resultPrice;
            uint256 oldVariance = rollingVariance;
            uint256 currentCount = count;

            // newMean = (count * oldMean + appraisal) / (count + 1)
            uint256 newMean = (currentCount * oldMean + appraisal) / (currentCount + 1);

            // deviationUpdate = count * (oldMean - newMean)^2
            uint256 meanDiff = oldMean > newMean ? oldMean - newMean : newMean - oldMean;
            uint256 deviationUpdate = currentCount * meanDiff * meanDiff;

            // updateTerm = (appraisal - newMean)^2
            uint256 appraisalDiff = appraisal > newMean ? appraisal - newMean : newMean - appraisal;
            uint256 updateTerm = appraisalDiff * appraisalDiff;

            // newVariance = (deviationUpdate + count * oldVariance + updateTerm) / (count + 1)
            uint256 newVariance = (deviationUpdate + currentCount * oldVariance + updateTerm) / (currentCount + 1);

            resultPrice = newMean;
            rollingVariance = newVariance;
            count = currentCount + 1;
        }

        emit Reveal(msg.sender, appraisal);
    }

    function mint() external payable {
        if (block.timestamp < mintStart) {
            revert WrongPhase();
        }
        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) {
            if (commits[msg.sender] != 0) {
                revert InvalidAction();
            }
            revert InvalidAction();
        }

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 lowerBound = resultPrice > flex * stdDev ? resultPrice - flex * stdDev : 0;
        uint256 upperBound = resultPrice + flex * stdDev;

        if (appraisal < lowerBound || appraisal > upperBound) {
            revert InsufficientPrice();
        }

        uint256 finalValue = resultPrice < minPrice ? minPrice : resultPrice;
        if (depositToken == address(0)) {
            if (msg.value < finalValue) {
                revert InsufficientValue();
            }
        }

        delete reveals[msg.sender];

        if (depositToken == address(0)) {
            (bool success, ) = payable(msg.sender).call{value: depositAmount}("");
            require(success, "Transfer failed");
        } else {
            bool success = IERC20(depositToken).transfer(msg.sender, depositAmount);
            require(success, "Transfer failed");
        }

        uint256 tokenId = totalSupply;
        _mint(msg.sender, tokenId);
        totalSupply++;
    }

    function forgo() external {
        if (block.timestamp < mintStart) {
            revert WrongPhase();
        }
        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) {
            revert InvalidAction();
        }

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 diff = appraisal > resultPrice ? appraisal - resultPrice : resultPrice - appraisal;

        uint256 lossPenalty = 0;
        if (stdDev != 0) {
            uint256 stdDevUnits = diff / stdDev;
            lossPenalty = (stdDevUnits * depositAmount) / 100 + (OUTLIER_FLEX * stdDevUnits * depositAmount) / 100;
        }

        uint256 amountTransfer = depositAmount - lossPenalty;

        delete reveals[msg.sender];

        if (depositToken == address(0)) {
            (bool success, ) = payable(msg.sender).call{value: amountTransfer}("");
            require(success, "Transfer failed");
        } else {
            bool success = IERC20(depositToken).transfer(msg.sender, amountTransfer);
            require(success, "Transfer failed");
        }
    }

    function lostReveal() external {
        if (block.timestamp < mintStart) {
            revert WrongPhase();
        }
        if (reveals[msg.sender] != 0 || commits[msg.sender] == 0) {
            revert InvalidAction();
        }

        delete commits[msg.sender];

        uint256 lossyDeposit = depositAmount - (depositAmount * 5000 / 10000);

        if (depositToken == address(0)) {
            (bool success, ) = payable(msg.sender).call{value: lossyDeposit}("");
            require(success, "Transfer failed");
        } else {
            bool success = IERC20(depositToken).transfer(msg.sender, lossyDeposit);
            require(success, "Transfer failed");
        }
    }

    function canMint() external view returns (bool mintable) {
        uint256 appraisal = reveals[msg.sender];
        if (appraisal == 0) return false;

        uint256 stdDev = FixedPointMathLib.sqrt(rollingVariance);
        uint256 lowerBound = resultPrice > flex * stdDev ? resultPrice - flex * stdDev : 0;
        uint256 upperBound = resultPrice + flex * stdDev;

        return appraisal >= lowerBound && appraisal <= upperBound;
    }

    function approve(address spender, uint256 id) public virtual {
        address owner = ownerOf[id];
        if (msg.sender != owner && !isApprovedForAll[owner][msg.sender]) {
            revert NotAuthorized();
        }
        getApproved[id] = spender;
        emit Approval(owner, spender, id);
    }

    function setApprovalForAll(address operator, bool approved) public virtual {
        isApprovedForAll[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function transferFrom(address from, address to, uint256 id) public virtual {
        if (ownerOf[id] != from) {
            revert WrongFrom();
        }
        if (to == address(0)) {
            revert InvalidRecipient();
        }
        if (msg.sender != from && getApproved[id] != msg.sender && !isApprovedForAll[from][msg.sender]) {
            revert NotAuthorized();
        }

        balanceOf[from]--;
        balanceOf[to]++;
        ownerOf[id] = to;

        delete getApproved[id];

        emit Transfer(from, to, id);
    }

    function safeTransferFrom(address from, address to, uint256 id) public virtual {
        transferFrom(from, to, id);
        if (to.code.length > 0) {
            try IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, "") returns (bytes4 retval) {
                if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                    revert UnsafeRecipient();
                }
            } catch {
                revert UnsafeRecipient();
            }
        }
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public virtual {
        transferFrom(from, to, id);
        if (to.code.length > 0) {
            try IERC721TokenReceiver(to).onERC721Received(msg.sender, from, id, data) returns (bytes4 retval) {
                if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                    revert UnsafeRecipient();
                }
            } catch {
                revert UnsafeRecipient();
            }
        }
    }

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return
            interfaceId == 0x01ffc9a7 || // ERC165 Interface ID for ERC165
            interfaceId == 0x80ac58cd || // ERC165 Interface ID for ERC721
            interfaceId == 0x5b5e139f;   // ERC165 Interface ID for ERC721Metadata
    }

    function tokenURI(uint256 id) public view virtual returns (string memory);

    function _mint(address to, uint256 id) internal virtual {
        if (to == address(0)) {
            revert InvalidRecipient();
        }
        if (ownerOf[id] != address(0)) {
            revert AlreadyMinted();
        }

        balanceOf[to]++;
        ownerOf[id] = to;

        emit Transfer(address(0), to, id);
    }

    function _burn(uint256 id) internal virtual {
        address owner = ownerOf[id];
        if (owner == address(0)) {
            revert NotMinted();
        }

        balanceOf[owner]--;
        delete ownerOf[id];
        delete getApproved[id];

        emit Transfer(owner, address(0), id);
    }

    function _safeMint(address to, uint256 id) internal virtual {
        _mint(to, id);
        if (to.code.length > 0) {
            try IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, "") returns (bytes4 retval) {
                if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                    revert UnsafeRecipient();
                }
            } catch {
                revert UnsafeRecipient();
            }
        }
    }

    function _safeMint(address to, uint256 id, bytes memory data) internal virtual {
        _mint(to, id);
        if (to.code.length > 0) {
            try IERC721TokenReceiver(to).onERC721Received(msg.sender, address(0), id, data) returns (bytes4 retval) {
                if (retval != IERC721TokenReceiver.onERC721Received.selector) {
                    revert UnsafeRecipient();
                }
            } catch {
                revert UnsafeRecipient();
            }
        }
    }
}
