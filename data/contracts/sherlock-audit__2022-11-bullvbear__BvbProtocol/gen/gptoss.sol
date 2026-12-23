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

contract BvbProtocol is
    EIP712("BullvBear", "1"),
    Ownable,
    ReentrancyGuard,
    ERC721TokenReceiver
{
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
    event SoldPosition(
        bytes32 sellOrderHash,
        SellOrder sellOrder,
        bytes32 orderHash,
        Order order,
        address indexed buyer
    );
    event TransferedPosition(bytes32 orderHash, bool isBull, address recipient);
    event CanceledOrder(bytes32 orderHash, Order order);
    event CanceledSellOrder(bytes32 sellOrderHash, SellOrder sellOrder);

    constructor(uint16 _fee, address _weth) {
        require(_weth != address(0), "WETH address zero");
        weth = payable(_weth);
        setFee(_fee);
    }

    /* --------------------------------------------------------------------- */
    /*                         Core Functionalities                           */
    /* --------------------------------------------------------------------- */

    function matchOrder(Order calldata order, bytes calldata signature)
        public
        payable
        nonReentrant
        returns (uint)
    {
        bytes32 orderHash = hashOrder(order);
        checkIsValidOrder(order, orderHash, signature);

        uint contractId = uint256(orderHash);
        require(bulls[contractId] == address(0), "ORDER_ALREADY_MATCHED");

        // Determine roles
        address bull;
        address bear;
        uint makerPrice;
        uint takerPrice;

        if (order.isBull) {
            bull = order.maker;
            bear = msg.sender;
            makerPrice = order.collateral;
            takerPrice = order.premium;
        } else {
            bull = msg.sender;
            bear = order.maker;
            makerPrice = order.premium;
            takerPrice = order.collateral;
        }

        // Fee accounting
        uint totalAmt = order.premium + order.collateral;
        uint feeAmt = (totalAmt * fee) / 1000;
        withdrawableFees[order.asset] += feeAmt;

        // Transfer maker side
        if (makerPrice > 0) {
            if (order.asset == address(weth) && msg.value > 0 && order.maker == msg.sender) {
                // not expected path
                revert("INVALID_ETH_VALUE");
            }
            IERC20(order.asset).safeTransferFrom(order.maker, address(this), makerPrice);
        }

        // Transfer taker side
        if (takerPrice > 0) {
            if (msg.value > 0) {
                require(order.asset == address(weth), "INCOMPATIBLE_ASSET_ETH_VALUE");
                require(msg.value == takerPrice, "INVALID_ETH_VALUE");
                WETH(weth).deposit{value: msg.value}();
                // WETH now in contract, no further action needed
            } else {
                IERC20(order.asset).safeTransferFrom(msg.sender, address(this), takerPrice);
            }
        }

        // Record positions and order
        bulls[contractId] = bull;
        bears[contractId] = bear;
        matchedOrders[contractId] = order;

        emit MatchedOrder(orderHash, bull, bear, order);
        return contractId;
    }

    function settleContract(Order calldata order, uint tokenId) public nonReentrant {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint256(orderHash);
        address bear = bears[contractId];
        address bull = bulls[contractId];
        require(msg.sender == bear, "ONLY_BEAR");
        require(block.timestamp < order.expiry, "EXPIRED_CONTRACT");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");

        // Transfer NFT
        bool transferred = false;
        try IERC721(order.collection).safeTransferFrom(bear, bull, tokenId) {
            transferred = true;
        } catch {
            // fallback to contract escrow
            IERC721(order.collection).safeTransferFrom(bear, address(this), tokenId);
            withdrawableCollectionTokenId[order.collection][tokenId] = bull;
        }

        // Transfer asset payout to bear
        uint payout = order.premium + order.collateral;
        if (payout > 0) {
            IERC20(order.asset).safeTransfer(bear, payout);
        }

        settledContracts[contractId] = true;
        emit SettledContract(orderHash, tokenId, order);
    }

    function reclaimContract(Order calldata order) public nonReentrant {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint256(orderHash);
        address bull = bulls[contractId];
        require(block.timestamp > order.expiry, "NOT_EXPIRED_CONTRACT");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");
        require(!reclaimedContracts[contractId], "RECLAIMED_CONTRACT");

        uint amount = order.premium + order.collateral;
        if (amount > 0) {
            IERC20(order.asset).safeTransfer(bull, amount);
        }

        reclaimedContracts[contractId] = true;
        emit ReclaimedContract(orderHash, order);
    }

    function withdrawToken(bytes32 orderHash, uint tokenId) public {
        uint contractId = uint256(orderHash);
        Order memory order = matchedOrders[contractId];
        address collection = order.collection;
        address recipient = withdrawableCollectionTokenId[collection][tokenId];
        require(recipient == msg.sender, "NOT_AUTHORIZED");
        // Transfer NFT
        IERC721(collection).safeTransferFrom(address(this), recipient, tokenId);
        withdrawableCollectionTokenId[collection][tokenId] = address(0);
        emit WithdrawnToken(orderHash, tokenId, recipient);
    }

    function buyPosition(SellOrder calldata sellOrder, bytes calldata signature)
        public
        payable
        nonReentrant
        returns (uint)
    {
        bytes32 sellOrderHash = hashSellOrder(sellOrder);
        Order memory order = matchedOrders[uint256(sellOrder.orderHash)];
        checkIsValidSellOrder(sellOrder, sellOrderHash, order, sellOrder.orderHash, signature);

        // Ensure not already bought
        require(boughtSellOrders[sellOrderHash].orderHash == bytes32(0), "SELL_ORDER_ALREADY_BOUGHT");
        require(!canceledSellOrders[sellOrderHash], "SELL_ORDER_CANCELED");

        // Transfer payment
        if (msg.value > 0) {
            require(sellOrder.asset == address(weth), "INCOMPATIBLE_ASSET_ETH_VALUE");
            require(msg.value >= sellOrder.price, "INVALID_ETH_VALUE");
            WETH(weth).deposit{value: msg.value}();
            IERC20(sellOrder.asset).safeTransfer(sellOrder.maker, msg.value);
        } else {
            if (sellOrder.price > 0) {
                IERC20(sellOrder.asset).safeTransferFrom(msg.sender, sellOrder.maker, sellOrder.price);
            }
        }

        // Update position
        uint contractId = uint256(sellOrder.orderHash);
        if (sellOrder.isBull) {
            require(bulls[contractId] == sellOrder.maker, "MAKER_NOT_BULL");
            bulls[contractId] = msg.sender;
        } else {
            require(bears[contractId] == sellOrder.maker, "MAKER_NOT_BEAR");
            bears[contractId] = msg.sender;
        }

        boughtSellOrders[sellOrderHash] = sellOrder;
        emit SoldPosition(sellOrderHash, sellOrder, sellOrder.orderHash, order, msg.sender);
        return uint256(sellOrderHash);
    }

    function transferPosition(bytes32 orderHash, bool isBull, address recipient) public {
        uint contractId = uint256(orderHash);
        if (isBull) {
            require(bulls[contractId] == msg.sender, "SENDER_NOT_BULL");
            bulls[contractId] = recipient;
        } else {
            require(bears[contractId] == msg.sender, "SENDER_NOT_BEAR");
            bears[contractId] = recipient;
        }
        emit TransferedPosition(orderHash, isBull, recipient);
    }

    function batchMatchOrders(Order[] calldata orders, bytes[] calldata signatures)
        external
        returns (uint[] memory)
    {
        require(orders.length == signatures.length, "INVALID_ORDERS_COUNT");
        uint[] memory ids = new uint[](orders.length);
        for (uint i = 0; i < orders.length; ++i) {
            ids[i] = matchOrder(orders[i], signatures[i]);
        }
        return ids;
    }

    function batchSettleContracts(Order[] calldata orders, uint[] calldata tokenIds) external {
        require(orders.length == tokenIds.length, "INVALID_ORDERS_COUNT");
        for (uint i = 0; i < orders.length; ++i) {
            settleContract(orders[i], tokenIds[i]);
        }
    }

    function batchReclaimContracts(Order[] calldata orders) external {
        for (uint i = 0; i < orders.length; ++i) {
            reclaimContract(orders[i]);
        }
    }

    function cancelOrder(Order memory order) external {
        bytes32 orderHash = hashOrder(order);
        require(msg.sender == order.maker, "NOT_SIGNER");
        require(!canceledOrders[orderHash], "ALREADY_CANCELED");
        uint contractId = uint256(orderHash);
        require(bulls[contractId] == address(0), "ORDER_MATCHED");
        canceledOrders[orderHash] = true;
        emit CanceledOrder(orderHash, order);
    }

    function cancelSellOrder(SellOrder memory sellOrder) external {
        bytes32 sellOrderHash = hashSellOrder(sellOrder);
        require(msg.sender == sellOrder.maker, "NOT_SIGNER");
        require(!canceledSellOrders[sellOrderHash], "ALREADY_CANCELED");
        require(boughtSellOrders[sellOrderHash].orderHash == bytes32(0), "POSITION_SOLD");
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

    /* --------------------------------------------------------------------- */
    /*                         Administrative Functions                        */
    /* --------------------------------------------------------------------- */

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
        require(amount > 0, "NO_FEES");
        withdrawableFees[asset] = 0;
        IERC20(asset).safeTransfer(recipient, amount);
        emit WithdrawnFees(asset, amount);
    }

    /* --------------------------------------------------------------------- */
    /*                         Helper & View Functions                         */
    /* --------------------------------------------------------------------- */

    function hashOrder(Order memory order) public view returns (bytes32) {
        bytes32 structHash = keccak256(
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
        return _hashTypedDataV4(structHash);
    }

    function hashSellOrder(SellOrder memory sellOrder) public view returns (bytes32) {
        bytes32 whitelistHash = keccak256(abi.encodePacked(sellOrder.whitelist));
        bytes32 structHash = keccak256(
            abi.encode(
                SELL_ORDER_TYPE_HASH,
                sellOrder.orderHash,
                sellOrder.price,
                sellOrder.start,
                sellOrder.end,
                sellOrder.nonce,
                sellOrder.maker,
                sellOrder.asset,
                whitelistHash,
                sellOrder.isBull
            )
        );
        return _hashTypedDataV4(structHash);
    }

    function isValidSignature(
        address signer,
        bytes32 orderHash,
        bytes calldata signature
    ) public pure returns (bool) {
        address recovered = ECDSA.recover(orderHash, signature);
        return recovered == signer;
    }

    function domainSeparatorV4() public view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function isWhitelisted(address[] memory whitelist, address buyer) public pure returns (bool) {
        if (whitelist.length == 0) return true;
        for (uint i = 0; i < whitelist.length; ++i) {
            if (whitelist[i] == buyer) return true;
        }
        return false;
    }

    function checkIsValidOrder(
        Order calldata order,
        bytes32 orderHash,
        bytes calldata signature
    ) public view {
        require(isValidSignature(order.maker, orderHash, signature), "INVALID_SIGNATURE");
        require(order.validity > block.timestamp, "EXPIRED_VALIDITY_TIME");
        require(!canceledOrders[orderHash], "ORDER_CANCELED");
        require(order.nonce >= minimumValidNonce[order.maker], "INVALID_NONCE");
        require(order.expiry > order.validity, "INVALID_EXPIRY_TIME");
        require(order.fee >= fee, "INVALID_FEE");
        require(allowedAsset[order.asset], "INVALID_ASSET");
        require(allowedCollection[order.collection], "INVALID_COLLECTION");
        if (msg.value > 0) {
            require(order.asset == address(weth), "INCOMPATIBLE_ASSET_ETH_VALUE");
            uint takerPrice = order.isBull ? order.premium : order.collateral;
            require(msg.value == takerPrice, "INVALID_ETH_VALUE");
        }
    }

    function checkIsValidSellOrder(
        SellOrder calldata sellOrder,
        bytes32 sellOrderHash,
        Order memory order,
        bytes32 orderHash,
        bytes calldata signature
    ) public view {
        require(isValidSignature(sellOrder.maker, sellOrderHash, signature), "INVALID_SIGNATURE");
        require(!canceledSellOrders[sellOrderHash], "SELL_ORDER_CANCELED");
        require(sellOrder.start <= block.timestamp, "INVALID_START_TIME");
        require(sellOrder.end >= block.timestamp, "SELL_ORDER_EXPIRED");
        require(sellOrder.nonce >= minimumValidNonceSell[sellOrder.maker], "INVALID_NONCE");
        require(allowedAsset[sellOrder.asset], "INVALID_ASSET");
        require(isWhitelisted(sellOrder.whitelist, msg.sender), "INVALID_BUYER");

        // Role checks
        uint contractId = uint256(sellOrder.orderHash);
        if (sellOrder.isBull) {
            require(bulls[contractId] == sellOrder.maker, "MAKER_NOT_BULL");
            require(!reclaimedContracts[contractId], "RECLAIMED_CONTRACT");
        } else {
            require(bears[contractId] == sellOrder.maker, "MAKER_NOT_BEAR");
            require(block.timestamp <= order.expiry, "CONTRACT_EXPIRED");
        }
        require(!settledContracts[contractId], "SETTLED_CONTRACT");
    }

    /* --------------------------------------------------------------------- */
    /*                         ERC721 Receiver Implementation                  */
    /* --------------------------------------------------------------------- */

    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure override returns (bytes4) {
        return ERC721TokenReceiver.onERC721Received.selector;
    }

    /* --------------------------------------------------------------------- */
    /*                         Fallback & Receive                               */
    /* --------------------------------------------------------------------- */

    receive() external payable {
        // Accept ETH only for WETH wrapping in matchOrder / buyPosition
    }
}
