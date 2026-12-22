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
    string public name;   // public state variable (getter)
    string public symbol;   // public state variable (getter)
    function tokenURI(uint256 id) public view virtual returns (string memory);
    uint256 public immutable depositAmount;   // public state variable (getter)
    uint256 public immutable minPrice;   // public state variable (getter)
    uint256 public immutable commitStart;   // public state variable (getter)
    uint256 public immutable revealStart;   // public state variable (getter)
    uint256 public immutable mintStart;   // public state variable (getter)
    address public immutable depositToken;   // public state variable (getter)
    uint256 public immutable flex;   // public state variable (getter)
    uint256 public constant OUTLIER_FLEX = 5;
    uint256 public rollingVariance;   // public state variable (getter)
    uint256 public count;   // public state variable (getter)
    uint256 public resultPrice;   // public state variable (getter)
    uint256 public totalSupply;   // public state variable (getter)
    mapping(address => bytes32) public commits;   // public state variable (getter)
    mapping(address => uint256) public reveals;   // public state variable (getter)
    mapping(address => uint256) public balanceOf;   // public state variable (getter)
    mapping(uint256 => address) public ownerOf;   // public state variable (getter)
    mapping(uint256 => address) public getApproved;   // public state variable (getter)
    mapping(address => mapping(address => bool)) public isApprovedForAll;   // public state variable (getter)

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
                              COMMIT-REVEAL
    //////////////////////////////////////////////////////////////*/

    function commit(bytes32 commitment) external payable {
        if (depositToken == address(0)) {
            if (msg.value < depositAmount) revert InsufficientDeposit();
        }
        if (block.timestamp < commitStart || block.timestamp >= revealStart) revert WrongPhase();

        if (depositToken != address(0)) {
            require(IERC20(depositToken).transferFrom(msg.sender, address(this), depositAmount));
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
        _updateStatistics(appraisal);

        emit Reveal(msg.sender, appraisal);
    }

    /*//////////////////////////////////////////////////////////////
                                 MINT
    //////////////////////////////////////////////////////////////*/

    function mint() external payable {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 finalValue = resultPrice < minPrice ? minPrice : resultPrice;
        if (depositToken == address(0) && msg.value < finalValue) revert InsufficientValue();

        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();
        if (!_withinBand(senderAppraisal, _stdDev())) revert InsufficientPrice();

        delete reveals[msg.sender];

        // Mint state is updated before external value transfers (checks-effects-interactions).
        uint256 tokenId = totalSupply;
        _mint(msg.sender, tokenId);
        totalSupply = tokenId + 1;

        _payout(msg.sender, depositAmount);
    }

    function forgo() external {
        if (block.timestamp < mintStart) revert WrongPhase();

        uint256 senderAppraisal = reveals[msg.sender];
        if (senderAppraisal == 0) revert InvalidAction();

        uint256 stdDev = _stdDev();
        uint256 diff = _absDiff(senderAppraisal, resultPrice);

        uint256 lossPenalty;
        if (stdDev != 0) {
            if (_withinBand(senderAppraisal, stdDev)) {
                lossPenalty = (diff / stdDev) * depositAmount / 100;
            }
            lossPenalty += OUTLIER_FLEX * (diff / stdDev) * depositAmount / 100;
        }

        // Reverts on underflow (checked arithmetic) if the penalty exceeds the deposit.
        uint256 amountTransfer = depositAmount - lossPenalty;

        delete reveals[msg.sender];

        _payout(msg.sender, amountTransfer);
    }

    function lostReveal() external {
        if (block.timestamp < mintStart) revert WrongPhase();
        if (reveals[msg.sender] != 0 || commits[msg.sender] == bytes32(0)) revert InvalidAction();

        delete commits[msg.sender];

        uint256 lossyDeposit = depositAmount - (depositAmount * 5000 / 10000);

        _payout(msg.sender, lossyDeposit);
    }

    function canMint() external view returns (bool mintable) {
        mintable = _withinBand(reveals[msg.sender], _stdDev());
    }

    /*//////////////////////////////////////////////////////////////
                                 ERC721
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

    function transferFrom(address from, address to, uint256 id) public virtual {
        if (from != ownerOf[id]) revert WrongFrom();
        if (to == address(0)) revert InvalidRecipient();
        if (
            msg.sender != from &&
            msg.sender != getApproved[id] &&
            !isApprovedForAll[from][msg.sender]
        ) revert NotAuthorized();

        balanceOf[from]--;
        balanceOf[to]++;
        ownerOf[id] = to;

        delete getApproved[id];

        emit Transfer(from, to, id);
    }

    function safeTransferFrom(address from, address to, uint256 id) public virtual {
        transferFrom(from, to, id);

        _checkOnERC721Received(from, to, id, "");
    }

    function safeTransferFrom(address from, address to, uint256 id, bytes memory data) public virtual {
        transferFrom(from, to, id);

        _checkOnERC721Received(from, to, id, data);
    }

    function supportsInterface(bytes4 interfaceId) public pure virtual returns (bool) {
        return
            interfaceId == 0x01ffc9a7 || // ERC165
            interfaceId == 0x80ac58cd || // ERC721
            interfaceId == 0x5b5e139f; // ERC721Metadata
    }

    /*//////////////////////////////////////////////////////////////
                             INTERNAL LOGIC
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

        _checkOnERC721Received(address(0), to, id, "");
    }

    function _safeMint(address to, uint256 id, bytes memory data) internal virtual {
        _mint(to, id);

        _checkOnERC721Received(address(0), to, id, data);
    }

    /*//////////////////////////////////////////////////////////////
                              PRIVATE HELPERS
    //////////////////////////////////////////////////////////////*/

    /// @dev Incremental mean/variance update for a newly revealed appraisal.
    function _updateStatistics(uint256 appraisal) private {
        uint256 n = count;

        if (n == 0) {
            resultPrice = appraisal;
        } else {
            uint256 oldMean = resultPrice;
            uint256 newMean = (n * oldMean + appraisal) / (n + 1);

            uint256 meanDiff = _absDiff(oldMean, newMean);
            uint256 valueDiff = _absDiff(appraisal, newMean);

            rollingVariance =
                (n * meanDiff * meanDiff + n * rollingVariance + valueDiff * valueDiff) / (n + 1);

            resultPrice = newMean;
        }

        count = n + 1;
    }

    function _stdDev() private pure returns (uint256) {
        return FixedPointMathLib.sqrt(_rollingVarianceSnapshot);
    }

    /// @dev Returns true if `appraisal` lies within [resultPrice - flex * stdDev, resultPrice + flex * stdDev].
    function _withinBand(uint256 appraisal, uint256 stdDev) private view returns (bool) {
        return _absDiff(appraisal, resultPrice) <= flex * stdDev;
    }

    function _absDiff(uint256 a, uint256 b) private pure returns (uint256) {
        return a > b ? a - b : b - a;
    }

    /// @dev Sends `amount` of the deposit asset (native or ERC20) to `to`.
    function _payout(address to, uint256 amount) private {
        if (depositToken == address(0)) {
            (bool success, ) = to.call{value: amount}("");
            require(success);
        } else {
            require(IERC20(depositToken).transfer(to, amount));
        }
    }

    /// @dev Enforces the ERC721 receiver safety check when `to` is a contract.
    function _checkOnERC721Received(address from, address to, uint256 id, bytes memory data) private {
        if (to.code.length == 0) return;

        (bool success, bytes memory result) = to.call(
            abi.encodeWithSelector(
                IERC721TokenReceiver.onERC721Received.selector,
                msg.sender,
                from,
                id,
                data
            )
        );

        if (
            !success ||
            result.length < 32 ||
            abi.decode(result, (bytes4)) != IERC721TokenReceiver.onERC721Received.selector
        ) revert UnsafeRecipient();
    }
}
