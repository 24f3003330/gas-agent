// SPDX-License-Identifier: MIT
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

    /*    TYPES    */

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

    /*    STATE    */

    bytes32 public constant ORDER_TYPE_HASH = keccak256(
        "Order(uint premium,uint collateral,uint validity,uint expiry,uint nonce,uint16 fee,address maker,address asset,address collection,bool isBull)"
    );

    bytes32 public constant SELL_ORDER_TYPE_HASH = keccak256(
        "SellOrder(bytes32 orderHash,uint price,uint start,uint end,uint nonce,address maker,address asset,address[] whitelist,bool isBull)"
    );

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

    /*    EVENTS    */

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

    /*    CONSTANTS    */

    uint256 private constant _FEE_DENOMINATOR = 1000;

    /*    CONSTRUCTOR    */

    constructor(uint16 _fee, address _weth) {
        weth = payable(_weth);
        setFee(_fee);
    }

    /*    USER METHODS    */

    function matchOrder(Order calldata order, bytes calldata signature) public payable nonReentrant returns (uint) {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint(orderHash);

        checkIsValidOrder(order, orderHash, signature);

        uint bullFees;
        uint bearFees;
        if (fee > 0) {
            unchecked {
                bullFees = (order.collateral * fee) / _FEE_DENOMINATOR;
                bearFees = (order.premium * fee) / _FEE_DENOMINATOR;
            }
            withdrawableFees[order.asset] += bullFees + bearFees;
        }

        address bull;
        address bear;
        uint makerPrice;
        uint takerPrice;

        if (order.isBull) {
            bull = order.maker;
            bear = msg.sender;
            makerPrice = order.collateral + bullFees;
            takerPrice = order.premium + bearFees;
        } else {
            bull = msg.sender;
            bear = order.maker;
            makerPrice = order.premium + bearFees;
            takerPrice = order.collateral + bullFees;
        }

        bulls[contractId] = bull;
        bears[contractId] = bear;

        if (msg.value > 0) {
            require(msg.value == takerPrice, "INVALID_ETH_VALUE");
            require(order.asset == weth, "INCOMPATIBLE_ASSET_ETH_VALUE");
            WETH(weth).deposit{value: msg.value}();
        } else if (takerPrice > 0) {
            IERC20(order.asset).safeTransferFrom(msg.sender, address(this), takerPrice);
        }

        if (makerPrice > 0) {
            IERC20(order.asset).safeTransferFrom(order.maker, address(this), makerPrice);
        }

        matchedOrders[contractId] = order;

        emit MatchedOrder(orderHash, bull, bear, order);
        return contractId;
    }

    function settleContract(Order calldata order, uint tokenId) public nonReentrant {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint(orderHash);
        address bear = bears[contractId];

        require(msg.sender == bear, "ONLY_BEAR");
        require(block.timestamp < order.expiry, "EXPIRED_CONTRACT");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");

        address bull = bulls[contractId];

        try IERC721(order.collection).safeTransferFrom(bear, bull, tokenId) {} catch (bytes memory) {
            IERC721(order.collection).safeTransferFrom(bear, address(this), tokenId);
            withdrawableCollectionTokenId[order.collection][tokenId] = bull;
        }

        uint bearAssetAmount = order.premium + order.collateral;
        if (bearAssetAmount > 0) {
            IERC20(order.asset).safeTransfer(bear, bearAssetAmount);
        }

        settledContracts[contractId] = true;
        emit SettledContract(orderHash, tokenId, order);
    }

    function reclaimContract(Order calldata order) public nonReentrant {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint(orderHash);
        address bull = bulls[contractId];

        require(block.timestamp > order.expiry, "NOT_EXPIRED_CONTRACT");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");
        require(!reclaimedContracts[contractId], "RECLAIMED_CONTRACT");

        uint bullAssetAmount = order.premium + order.collateral;
        if (bullAssetAmount > 0) {
            IERC20(order.asset).safeTransfer(bull, bullAssetAmount);
        }

        reclaimedContracts[contractId] = true;
        emit ReclaimedContract(orderHash, order);
    }

    function withdrawToken(bytes32 orderHash, uint tokenId) public {
        address collection = matchedOrders[uint(orderHash)].collection;
        address recipient = withdrawableCollectionTokenId[collection][tokenId];

        IERC721(collection).safeTransferFrom(address(this), recipient, tokenId);
        delete withdrawableCollectionTokenId[collection][tokenId];

        emit WithdrawnToken(orderHash, tokenId, recipient);
    }

    function buyPosition(SellOrder calldata sellOrder, bytes calldata signature) public payable nonReentrant returns (uint) {
        bytes32 orderHash = sellOrder.orderHash;
        bytes32 sellOrderHash = hashSellOrder(sellOrder);
        uint contractId = uint(orderHash);
        uint sellOrderId = uint(sellOrderHash);
        Order memory order = matchedOrders[contractId];

        checkIsValidSellOrder(sellOrder, sellOrderHash, order, orderHash, signature);
        require(sellOrder.whitelist.length == 0 || isWhitelisted(sellOrder.whitelist, msg.sender), "INVALID_BUYER");

        if (msg.value > 0) {
            require(msg.value >= sellOrder.price, "INVALID_ETH_VALUE");
            require(sellOrder.asset == weth, "INCOMPATIBLE_ASSET_ETH_VALUE");
            WETH(weth).deposit{value: msg.value}();
            IERC20(weth).safeTransfer(sellOrder.maker, msg.value);
        } else if (sellOrder.price > 0) {
            IERC20(sellOrder.asset).safeTransferFrom(msg.sender, sellOrder.maker, sellOrder.price);
        }

        if (sellOrder.isBull) {
            bulls[contractId] = msg.sender;
        } else {
            bears[contractId] = msg.sender;
        }

        boughtSellOrders[sellOrderHash] = sellOrder;
        emit SoldPosition(sellOrderHash, sellOrder, orderHash, order, msg.sender);
        return sellOrderId;
    }

    function transferPosition(bytes32 orderHash, bool isBull, address recipient) public {
        uint contractId = uint(orderHash);
        if (isBull) {
            require(msg.sender == bulls[contractId], "SENDER_NOT_BULL");
            bulls[contractId] = recipient;
        } else {
            require(msg.sender == bears[contractId], "SENDER_NOT_BEAR");
            bears[contractId] = recipient;
        }
        emit TransferedPosition(orderHash, isBull, recipient);
    }

    function batchMatchOrders(Order[] calldata orders, bytes[] calldata signatures) external returns (uint[] memory) {
        require(orders.length == signatures.length, "INVALID_ORDERS_COUNT");
        uint[] memory contractIds = new uint[](orders.length);
        for (uint i; i < orders.length; ) {
            contractIds[i] = matchOrder(orders[i], signatures[i]);
            unchecked { ++i; }
        }
        return contractIds;
    }

    function batchSettleContracts(Order[] calldata orders, uint[] calldata tokenIds) external {
        require(orders.length == tokenIds.length, "INVALID_ORDERS_COUNT");
        for (uint i; i < orders.length; ) {
            settleContract(orders[i], tokenIds[i]);
            unchecked { ++i; }
        }
    }

    function batchReclaimContracts(Order[] calldata orders) external {
        for (uint i; i < orders.length; ) {
            reclaimContract(orders[i]);
            unchecked { ++i; }
        }
    }

    function cancelOrder(Order memory order) external {
        require(order.maker == msg.sender, "NOT_SIGNER");
        bytes32 orderHash = hashOrder(order);
        require(!canceledOrders[orderHash], "ALREADY_CANCELED");
        require(matchedOrders[uint(orderHash)].maker == address(0), "ORDER_MATCHED");
        canceledOrders[orderHash] = true;
        emit CanceledOrder(orderHash, order);
    }

    function cancelSellOrder(SellOrder memory sellOrder) external {
        require(sellOrder.maker == msg.sender, "NOT_SIGNER");
        bytes32 sellOrderHash = hashSellOrder(sellOrder);
        require(!canceledSellOrders[sellOrderHash], "ALREADY_CANCELED");
        require(boughtSellOrders[sellOrderHash].maker == address(0), "POSITION_SOLD");
        canceledSellOrders[sellOrderHash] = true;
        emit CanceledSellOrder(sellOrderHash, sellOrder);
    }

    function setMinimumValidNonce(uint _minimumValidNonce) external {
        require(_minimumValidNonce > minimumValidNonce[msg.sender], "NONCE_TOO_LOW");
        minimumValidNonce[msg.sender] = _minimumValidNonce;
        emit UpdatedMinimumValidNonce(msg.sender, _minimumValidNonce);
    }

    function setMinimumValidNonceSell(uint _minimumValidNonceSell) external {
        require(_minimumValidNonceSell > minimumValidNonceSell[msg.sender], "NONCE_TOO_LOW");
        minimumValidNonceSell[msg.sender] = _minimumValidNonceSell;
        emit UpdatedMinimumValidNonceSell(msg.sender, _minimumValidNonceSell);
    }

    /*    EIP712    */

    function hashOrder(Order memory order) public view returns (bytes32) {
        bytes32 orderHash = keccak256(
            abi.encode(
                ORDER_TYPE_HASH,
                order.premium,
                order.collateral,
                order.validity,
                order.expiry,
                order.nonce,
                order.fee,
                order.maker,
                order.asset,
                order.collection,
                order.isBull
            )
        );
        return _hashTypedDataV4(orderHash);
    }

    function hashSellOrder(SellOrder memory sellOrder) public view returns (bytes32) {
        bytes32 sellOrderHash = keccak256(
            abi.encode(
                SELL_ORDER_TYPE_HASH,
                sellOrder.orderHash,
                sellOrder.price,
                sellOrder.start,
                sellOrder.end,
                sellOrder.nonce,
                sellOrder.maker,
                sellOrder.asset,
                keccak256(abi.encodePacked(sellOrder.whitelist)),
                sellOrder.isBull
            )
        );
        return _hashTypedDataV4(sellOrderHash);
    }

    function isValidSignature(address signer, bytes32 orderHash, bytes calldata signature) public pure returns (bool) {
        return ECDSA.recover(orderHash, signature) == signer;
    }

    function domainSeparatorV4() public view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /*    HELPERS METHODS    */

    function isWhitelisted(address[] memory whitelist, address buyer) public pure returns (bool) {
        for (uint i; i < whitelist.length; ) {
            if (buyer == whitelist[i]) {
                return true;
            }
            unchecked { ++i; }
        }
        return false;
    }

    function checkIsValidOrder(Order calldata order, bytes32 orderHash, bytes calldata signature) public view {
        require(isValidSignature(order.maker, orderHash, signature), "INVALID_SIGNATURE");
        require(order.validity > block.timestamp, "EXPIRED_VALIDITY_TIME");
        require(!canceledOrders[orderHash], "ORDER_CANCELED");
        require(order.nonce >= minimumValidNonce[order.maker], "INVALID_NONCE");
        require(order.expiry > order.validity, "INVALID_EXPIRY_TIME");
        require(order.fee >= fee, "INVALID_FEE");
        require(allowedAsset[order.asset], "INVALID_ASSET");
        require(allowedCollection[order.collection], "INVALID_COLLECTION");
        require(bulls[uint(orderHash)] == address(0), "ORDER_ALREADY_MATCHED");
    }

    function checkIsValidSellOrder(
        SellOrder calldata sellOrder,
        bytes32 sellOrderHash,
        Order memory order,
        bytes32 orderHash,
        bytes calldata signature
    ) public view {
        uint contractId = uint(orderHash);
        require(isValidSignature(sellOrder.maker, sellOrderHash, signature), "INVALID_SIGNATURE");

        if (sellOrder.isBull) {
            require(sellOrder.maker == bulls[contractId], "MAKER_NOT_BULL");
            require(!reclaimedContracts[contractId], "RECLAIMED_CONTRACT");
        } else {
            require(sellOrder.maker == bears[contractId], "MAKER_NOT_BEAR");
            require(block.timestamp < order.expiry, "CONTRACT_EXPIRED");
        }

        require(boughtSellOrders[sellOrderHash].maker == address(0), "SELL_ORDER_ALREADY_BOUGHT");
        require(!canceledSellOrders[sellOrderHash], "SELL_ORDER_CANCELED");
        require(block.timestamp >= sellOrder.start, "INVALID_START_TIME");
        require(block.timestamp <= sellOrder.end, "SELL_ORDER_EXPIRED");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");
        require(sellOrder.nonce >= minimumValidNonceSell[sellOrder.maker], "INVALID_NONCE");
        require(allowedAsset[sellOrder.asset], "INVALID_ASSET");
    }

    /*    OWNER METHODS    */

    function setAllowedCollection(address collection, bool allowed) public onlyOwner {
        allowedCollection[collection] = allowed;
        emit AllowCollection(collection, allowed);
    }

    function setAllowedAsset(address asset, bool allowed) public onlyOwner {
        allowedAsset[asset] = allowed;
        emit AllowAsset(asset, allowed);
    }

    function setFee(uint16 _fee) public onlyOwner {
        require(_fee <= 50, "INVALID_FEE_RATE");
        fee = _fee;
        emit UpdatedFee(_fee);
    }

    function withdrawFees(address asset, address recipient) external onlyOwner {
        uint amount = withdrawableFees[asset];
        withdrawableFees[asset] = 0;
        IERC20(asset).safeTransfer(recipient, amount);
        emit WithdrawnFees(asset, amount);
    }
}
