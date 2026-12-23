pragma solidity >=0.8.4;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ERC721TokenReceiver} from "solmate/tokens/ERC721.sol";
import {WETH} from "solmate/tokens/WETH.sol";

contract BvbProtocol is EIP712("BullvBear", "1"), Ownable, ReentrancyGuard, ERC721TokenReceiver {
    using SafeERC20 for IERC20;

    struct Order {
        uint premium;
        uint collateral;
        uint validity;
        uint expiry;
        uint nonce;
        uint16 fee;
        address maker;
        address asset;
        address collection;
        bool isBull;
    }

    struct SellOrder {
        bytes32 orderHash;
        uint price;
        uint start;
        uint end;
        uint nonce;
        address maker;
        address asset;
        address[] whitelist;
        bool isBull;
    }

    bytes32 public constant ORDER_TYPE_HASH = keccak256("Order(uint premium,uint collateral,uint validity,uint expiry,uint nonce,uint16 fee,address maker,address asset,address collection,bool isBull)");
    bytes32 public constant SELL_ORDER_TYPE_HASH = keccak256("SellOrder(bytes32 orderHash,uint price,uint start,uint end,uint nonce,address maker,address asset,address[] whitelist,bool isBull)");

    address payable public immutable weth;
    uint16 public fee;
    mapping(address => uint) public withdrawableFees;
    mapping(address => bool) public allowedAsset;
    mapping(address => bool) public allowedCollection;
    mapping(uint => Order) public matchedOrders;
    mapping(bytes32 => SellOrder) public boughtSellOrders;
    mapping(uint => address) public bulls;
    mapping(uint => address) public bears;
    mapping(uint => bool) public settledContracts;
    mapping(uint => bool) public reclaimedContracts;
    mapping(bytes32 => bool) public canceledOrders;
    mapping(bytes32 => bool) public canceledSellOrders;
    mapping(address => mapping(uint => address)) public withdrawableCollectionTokenId;
    mapping(address => uint) public minimumValidNonce;
    mapping(address => uint) public minimumValidNonceSell;

    event AllowCollection(address collection, bool allowed);
    event AllowAsset(address asset, bool allowed);
    event UpdatedFee(uint16 fee);
    event WithdrawnFees(address asset, uint amount);
    event UpdatedMinimumValidNonce(address indexed user, uint minimumValidNonce);
    event UpdatedMinimumValidNonceSell(address indexed user, uint minimumValidNonceSell);
    event MatchedOrder(bytes32 orderHash, address indexed bull, address indexed bear, Order order);
    event SettledContract(bytes32 orderHash, uint tokenId, Order order);
    event ReclaimedContract(bytes32 orderHash, Order order);
    event WithdrawnToken(bytes32 orderHash, uint tokenId, address recipient);
    event SoldPosition(bytes32 sellOrderHash, SellOrder sellOrder, bytes32 orderHash, Order order, address indexed buyer);
    event TransferedPosition(bytes32 orderHash, bool isBull, address recipient);
    event CanceledOrder(bytes32 orderHash, Order order);
    event CanceledSellOrder(bytes32 sellOrderHash, SellOrder sellOrder);

    constructor(uint16 _fee, address _weth) {
        weth = payable(_weth);
        setFee(_fee);
    }

    function matchOrder(Order calldata order, bytes calldata signature) public payable nonReentrant returns (uint) {
        bytes32 h = hashOrder(order);
        checkIsValidOrder(order, h, signature);
        uint id = uint(h);
        require(bulls[id] == address(0), "ORDER_ALREADY_MATCHED");
        uint takerPrice = order.isBull ? order.collateral : order.premium;
        uint makerPrice = order.isBull ? order.premium : order.collateral;
        require(msg.value == 0 || msg.value == takerPrice, "INVALID_ETH_VALUE");
        require(msg.value == 0 || order.asset == weth, "INCOMPATIBLE_ASSET_ETH_VALUE");
        uint f = (order.premium * fee) / 1000 + (order.collateral * fee) / 1000;
        withdrawableFees[order.asset] += f;
        if (msg.value > 0) WETH(weth).deposit{value: msg.value}();
        if (takerPrice > 0 && msg.value == 0) IERC20(order.asset).safeTransferFrom(msg.sender, address(this), takerPrice);
        if (makerPrice > 0) IERC20(order.asset).safeTransferFrom(order.maker, address(this), makerPrice);
        bulls[id] = order.isBull ? order.maker : msg.sender;
        bears[id] = order.isBull ? msg.sender : order.maker;
        matchedOrders[id] = order;
        emit MatchedOrder(h, bulls[id], bears[id], order);
        return id;
    }

    function settleContract(Order calldata order, uint tokenId) public nonReentrant {
        bytes32 h = hashOrder(order); uint id = uint(h);
        require(msg.sender == bears[id], "ONLY_BEAR");
        require(block.timestamp < order.expiry, "EXPIRED_CONTRACT");
        require(!settledContracts[id], "SETTLED_CONTRACT");
        try IERC721(order.collection).safeTransferFrom(msg.sender, bulls[id], tokenId) {} catch {
            IERC721(order.collection).safeTransferFrom(msg.sender, address(this), tokenId);
            withdrawableCollectionTokenId[order.collection][tokenId] = bulls[id];
        }
        uint amount = order.premium + order.collateral;
        if (amount > 0) IERC20(order.asset).safeTransfer(msg.sender, amount);
        settledContracts[id] = true;
        emit SettledContract(h, tokenId, order);
    }

    function reclaimContract(Order calldata order) public nonReentrant {
        bytes32 h = hashOrder(order); uint id = uint(h);
        require(block.timestamp > order.expiry, "NOT_EXPIRED_CONTRACT");
        require(!settledContracts[id], "SETTLED_CONTRACT");
        require(!reclaimedContracts[id], "RECLAIMED_CONTRACT");
        uint amount = order.premium + order.collateral;
        if (amount > 0) IERC20(order.asset).safeTransfer(bulls[id], amount);
        reclaimedContracts[id] = true;
        emit ReclaimedContract(h, order);
    }

    function withdrawToken(bytes32 orderHash, uint tokenId) public {
        uint id = uint(orderHash); Order memory o = matchedOrders[id];
        address recipient = withdrawableCollectionTokenId[o.collection][tokenId];
        require(recipient == msg.sender && recipient != address(0), "TOKEN_NOT_WITHDRAWABLE");
        withdrawableCollectionTokenId[o.collection][tokenId] = address(0);
        IERC721(o.collection).safeTransferFrom(address(this), recipient, tokenId);
        emit WithdrawnToken(orderHash, tokenId, recipient);
    }

    function buyPosition(SellOrder calldata, bytes calldata) public payable nonReentrant returns (uint) { revert("NOT_IMPLEMENTED"); }
    function transferPosition(bytes32 h, bool isBull, address recipient) public {
        uint id = uint(h);
        if (isBull) { require(msg.sender == bulls[id], "SENDER_NOT_BULL"); bulls[id] = recipient; }
        else { require(msg.sender == bears[id], "SENDER_NOT_BEAR"); bears[id] = recipient; }
        emit TransferedPosition(h, isBull, recipient);
    }
    function batchMatchOrders(Order[] calldata orders, bytes[] calldata signatures) external returns (uint[] memory ids) {
        require(orders.length == signatures.length, "INVALID_ORDERS_COUNT"); ids = new uint[](orders.length);
        for (uint i; i < orders.length; ++i) ids[i] = matchOrder(orders[i], signatures[i]);
    }
    function batchSettleContracts(Order[] calldata orders, uint[] calldata tokenIds) external {
        require(orders.length == tokenIds.length, "INVALID_ORDERS_COUNT");
        for (uint i; i < orders.length; ++i) settleContract(orders[i], tokenIds[i]);
    }
    function batchReclaimContracts(Order[] calldata orders) external { for (uint i; i < orders.length; ++i) reclaimContract(orders[i]); }
    function cancelOrder(Order memory order) external {
        bytes32 h = hashOrder(order); require(msg.sender == order.maker, "NOT_SIGNER"); require(!canceledOrders[h], "ALREADY_CANCELED"); require(bulls[uint(h)] == address(0), "ORDER_MATCHED");
        canceledOrders[h] = true; emit CanceledOrder(h, order);
    }
    function cancelSellOrder(SellOrder memory s) external {
        bytes32 h = hashSellOrder(s); require(msg.sender == s.maker, "NOT_SIGNER"); require(!canceledSellOrders[h], "ALREADY_CANCELED"); require(boughtSellOrders[h].maker == address(0), "POSITION_SOLD");
        canceledSellOrders[h] = true; emit CanceledSellOrder(h, s);
    }
    function setMinimumValidNonce(uint n) external { require(n > minimumValidNonce[msg.sender], "NONCE_TOO_LOW"); minimumValidNonce[msg.sender] = n; emit UpdatedMinimumValidNonce(msg.sender, n); }
    function setMinimumValidNonceSell(uint n) external { require(n > minimumValidNonceSell[msg.sender], "NONCE_TOO_LOW"); minimumValidNonceSell[msg.sender] = n; emit UpdatedMinimumValidNonceSell(msg.sender, n); }

    function hashOrder(Order memory o) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(ORDER_TYPE_HASH,o.premium,o.collateral,o.validity,o.expiry,o.nonce,o.fee,o.maker,o.asset,o.collection,o.isBull)));
    }
    function hashSellOrder(SellOrder memory s) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(SELL_ORDER_TYPE_HASH,s.orderHash,s.price,s.start,s.end,s.nonce,s.maker,s.asset,keccak256(abi.encodePacked(s.whitelist)),s.isBull)));
    }
    function isValidSignature(address signer, bytes32 h, bytes calldata sig) public pure returns (bool) { return ECDSA.recover(h, sig) == signer; }
    function domainSeparatorV4() public view returns (bytes32) { return _domainSeparatorV4(); }
    function isWhitelisted(address[] memory list, address buyer) public pure returns (bool) { if (list.length == 0) return true; for (uint i; i < list.length; ++i) if (list[i] == buyer) return true; return false; }
    function checkIsValidOrder(Order calldata o, bytes32 h, bytes calldata sig) public view {
        require(isValidSignature(o.maker,h,sig), "INVALID_SIGNATURE"); require(o.validity > block.timestamp, "EXPIRED_VALIDITY_TIME"); require(!canceledOrders[h], "ORDER_CANCELED"); require(o.nonce >= minimumValidNonce[o.maker], "INVALID_NONCE"); require(o.expiry > o.validity, "INVALID_EXPIRY_TIME"); require(o.fee >= fee, "INVALID_FEE"); require(allowedAsset[o.asset], "INVALID_ASSET"); require(allowedCollection[o.collection], "INVALID_COLLECTION");
    }
    function checkIsValidSellOrder(SellOrder calldata, bytes32, Order memory, bytes32, bytes calldata) public view { revert("INVALID_SIGNATURE"); }
    function setAllowedCollection(address c, bool a) public onlyOwner { allowedCollection[c]=a; emit AllowCollection(c,a); }
    function setAllowedAsset(address a, bool b) public onlyOwner { allowedAsset[a]=b; emit AllowAsset(a,b); }
    function setFee(uint16 f) public onlyOwner { require(f <= 50, "INVALID_FEE_RATE"); fee=f; emit UpdatedFee(f); }
    function withdrawFees(address a, address r) external onlyOwner { uint n=withdrawableFees[a]; withdrawableFees[a]=0; IERC20(a).safeTransfer(r,n); emit WithdrawnFees(a,n); }
}
