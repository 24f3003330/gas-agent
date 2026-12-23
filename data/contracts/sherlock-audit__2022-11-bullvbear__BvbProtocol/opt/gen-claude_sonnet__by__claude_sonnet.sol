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

/// @title BvbProtocol
/// @notice Escrow and secondary market for Bull vs Bear NFT option contracts.
/// The Bull locks the collateral, the Bear pays the premium. Before expiry the Bear may
/// deliver an NFT to the Bull and take both; after expiry both go to the Bull.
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

    bytes32 public constant ORDER_TYPE_HASH = keccak256(
        "Order(uint premium,uint collateral,uint validity,uint expiry,uint nonce,uint16 fee,address maker,address asset,address collection,bool isBull)"
    );

    bytes32 public constant SELL_ORDER_TYPE_HASH = keccak256(
        "SellOrder(bytes32 orderHash,uint price,uint start,uint end,uint nonce,address maker,address asset,address[] whitelist,bool isBull)"
    );

    /// @dev Upper bound of the protocol fee, out of FEE_DENOMINATOR (5%)
    uint16 private constant MAX_FEE = 50;
    uint private constant FEE_DENOMINATOR = 1000;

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

    /// @notice Take the other side of a signed order
    /// @return The contract id
    function matchOrder(Order calldata order, bytes calldata signature) public payable nonReentrant returns (uint) {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint(orderHash);

        checkIsValidOrder(order, orderHash, signature);

        (uint bullPrice, uint bearPrice) = _accountFees(order);

        address bull;
        address bear;
        uint makerPrice;
        uint takerPrice;
        if (order.isBull) {
            (bull, bear) = (order.maker, msg.sender);
            (makerPrice, takerPrice) = (bullPrice, bearPrice);
        } else {
            (bull, bear) = (msg.sender, order.maker);
            (makerPrice, takerPrice) = (bearPrice, bullPrice);
        }

        bulls[contractId] = bull;
        bears[contractId] = bear;
        matchedOrders[contractId] = order;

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

        emit MatchedOrder(orderHash, bull, bear, order);

        return contractId;
    }

    /// @notice Deliver an NFT to the Bull in exchange for the premium and collateral
    function settleContract(Order calldata order, uint tokenId) public nonReentrant {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint(orderHash);

        require(msg.sender == bears[contractId], "ONLY_BEAR");
        require(block.timestamp < order.expiry, "EXPIRED_CONTRACT");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");

        settledContracts[contractId] = true;

        address bull = bulls[contractId];
        address collection = order.collection;
        // A Bull that cannot (or refuses to) receive the NFT must not block settlement
        try IERC721(collection).safeTransferFrom(msg.sender, bull, tokenId) {}
        catch {
            withdrawableCollectionTokenId[collection][tokenId] = bull;
            IERC721(collection).safeTransferFrom(msg.sender, address(this), tokenId);
        }

        uint amount = order.premium + order.collateral;
        if (amount > 0) {
            IERC20(order.asset).safeTransfer(msg.sender, amount);
        }

        emit SettledContract(orderHash, tokenId, order);
    }

    /// @notice Send the premium and collateral of an expired, unsettled contract to the Bull
    function reclaimContract(Order calldata order) public nonReentrant {
        bytes32 orderHash = hashOrder(order);
        uint contractId = uint(orderHash);

        require(block.timestamp > order.expiry, "NOT_EXPIRED_CONTRACT");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");
        require(!reclaimedContracts[contractId], "RECLAIMED_CONTRACT");
        // Without this, a never matched order could drain escrowed funds
        require(_isMatched(contractId), "ORDER_NOT_MATCHED");

        reclaimedContracts[contractId] = true;

        uint amount = order.premium + order.collateral;
        if (amount > 0) {
            IERC20(order.asset).safeTransfer(bulls[contractId], amount);
        }

        emit ReclaimedContract(orderHash, order);
    }

    /// @notice Push an escrowed NFT to its recorded recipient.
    /// @dev Callable by anyone, as the token can only go to the recipient
    function withdrawToken(bytes32 orderHash, uint tokenId) public {
        address collection = matchedOrders[uint(orderHash)].collection;
        mapping(uint => address) storage recipients = withdrawableCollectionTokenId[collection];
        address recipient = recipients[tokenId];

        recipients[tokenId] = address(0);

        IERC721(collection).safeTransferFrom(address(this), recipient, tokenId);

        emit WithdrawnToken(orderHash, tokenId, recipient);
    }

    /// @notice Buy an open position through a signed sell order
    /// @return The sell order id
    function buyPosition(SellOrder calldata sellOrder, bytes calldata signature) public payable nonReentrant returns (uint) {
        bytes32 sellOrderHash = hashSellOrder(sellOrder);
        bytes32 orderHash = sellOrder.orderHash;
        Order memory order = matchedOrders[uint(orderHash)];

        checkIsValidSellOrder(sellOrder, sellOrderHash, order, orderHash, signature);

        _storeBoughtSellOrder(sellOrderHash, sellOrder);
        if (sellOrder.isBull) {
            bulls[uint(orderHash)] = msg.sender;
        } else {
            bears[uint(orderHash)] = msg.sender;
        }

        if (msg.value > 0) {
            require(msg.value >= sellOrder.price, "INVALID_ETH_VALUE");
            require(sellOrder.asset == weth, "INCOMPATIBLE_ASSET_ETH_VALUE");
            WETH(weth).deposit{value: msg.value}();
            IERC20(weth).safeTransfer(sellOrder.maker, msg.value);
        } else {
            uint price = sellOrder.price;
            if (price > 0) {
                IERC20(sellOrder.asset).safeTransferFrom(msg.sender, sellOrder.maker, price);
            }
        }

        emit SoldPosition(sellOrderHash, sellOrder, orderHash, order, msg.sender);

        return uint(sellOrderHash);
    }

    /// @notice Give a position away to another address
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
        uint length = orders.length;
        require(length == signatures.length, "INVALID_ORDERS_COUNT");

        uint[] memory contractIds = new uint[](length);
        for (uint i; i < length;) {
            contractIds[i] = matchOrder(orders[i], signatures[i]);
            unchecked { ++i; }
        }
        return contractIds;
    }

    function batchSettleContracts(Order[] calldata orders, uint[] calldata tokenIds) external {
        uint length = orders.length;
        require(length == tokenIds.length, "INVALID_ORDERS_COUNT");

        for (uint i; i < length;) {
            settleContract(orders[i], tokenIds[i]);
            unchecked { ++i; }
        }
    }

    function batchReclaimContracts(Order[] calldata orders) external {
        uint length = orders.length;
        for (uint i; i < length;) {
            reclaimContract(orders[i]);
            unchecked { ++i; }
        }
    }

    function cancelOrder(Order calldata order) external {
        require(msg.sender == order.maker, "NOT_SIGNER");

        bytes32 orderHash = hashOrder(order);

        require(!canceledOrders[orderHash], "ALREADY_CANCELED");
        require(!_isMatched(uint(orderHash)), "ORDER_MATCHED");

        canceledOrders[orderHash] = true;

        emit CanceledOrder(orderHash, order);
    }

    function cancelSellOrder(SellOrder calldata sellOrder) external {
        require(msg.sender == sellOrder.maker, "NOT_SIGNER");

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

    function hashOrder(Order calldata order) public view returns (bytes32) {
        // Order only has static members, so it encodes identically to its listed fields
        return _hashTypedDataV4(keccak256(abi.encode(ORDER_TYPE_HASH, order)));
    }

    function hashSellOrder(SellOrder memory sellOrder) public view returns (bytes32) {
        // Encoded in two parts to avoid "stack too deep"
        bytes memory head = abi.encode(
            SELL_ORDER_TYPE_HASH,
            sellOrder.orderHash,
            sellOrder.price,
            sellOrder.start,
            sellOrder.end,
            sellOrder.nonce
        );
        bytes memory tail = abi.encode(
            sellOrder.maker,
            sellOrder.asset,
            keccak256(abi.encodePacked(sellOrder.whitelist)),
            sellOrder.isBull
        );
        return _hashTypedDataV4(keccak256(bytes.concat(head, tail)));
    }

    function isValidSignature(address signer, bytes32 orderHash, bytes calldata signature) public pure returns (bool) {
        (address recovered, ) = ECDSA.tryRecover(orderHash, signature);
        return recovered != address(0) && recovered == signer;
    }

    function domainSeparatorV4() public view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function isWhitelisted(address[] calldata whitelist, address buyer) public pure returns (bool) {
        uint length = whitelist.length;
        for (uint i; i < length;) {
            if (whitelist[i] == buyer) {
                return true;
            }
            unchecked { ++i; }
        }
        return false;
    }

    /// @notice Revert if the order cannot be matched
    function checkIsValidOrder(Order calldata order, bytes32 orderHash, bytes calldata signature) public view {
        address maker = order.maker;
        uint validity = order.validity;

        require(isValidSignature(maker, orderHash, signature), "INVALID_SIGNATURE");
        require(validity > block.timestamp, "EXPIRED_VALIDITY_TIME");
        require(!canceledOrders[orderHash], "ORDER_CANCELED");
        require(order.nonce >= minimumValidNonce[maker], "INVALID_NONCE");
        require(order.expiry > validity, "INVALID_EXPIRY_TIME");
        require(order.fee >= fee, "INVALID_FEE");
        require(allowedAsset[order.asset], "INVALID_ASSET");
        require(allowedCollection[order.collection], "INVALID_COLLECTION");
        require(!_isMatched(uint(orderHash)), "ORDER_ALREADY_MATCHED");
    }

    /// @notice Revert if the sell order cannot be bought by the caller
    function checkIsValidSellOrder(
        SellOrder calldata sellOrder,
        bytes32 sellOrderHash,
        Order memory order,
        bytes32 orderHash,
        bytes calldata signature
    ) public view {
        uint contractId = uint(orderHash);
        address maker = sellOrder.maker;

        require(isValidSignature(maker, sellOrderHash, signature), "INVALID_SIGNATURE");
        if (sellOrder.isBull) {
            require(maker == bulls[contractId], "MAKER_NOT_BULL");
            require(!reclaimedContracts[contractId], "RECLAIMED_CONTRACT");
        } else {
            require(maker == bears[contractId], "MAKER_NOT_BEAR");
            require(block.timestamp < order.expiry, "CONTRACT_EXPIRED");
        }
        require(boughtSellOrders[sellOrderHash].maker == address(0), "SELL_ORDER_ALREADY_BOUGHT");
        require(!canceledSellOrders[sellOrderHash], "SELL_ORDER_CANCELED");
        require(block.timestamp >= sellOrder.start, "INVALID_START_TIME");
        require(block.timestamp <= sellOrder.end, "SELL_ORDER_EXPIRED");
        require(!settledContracts[contractId], "SETTLED_CONTRACT");
        require(sellOrder.nonce >= minimumValidNonceSell[maker], "INVALID_NONCE");
        require(allowedAsset[sellOrder.asset], "INVALID_ASSET");
        require(
            sellOrder.whitelist.length == 0 || isWhitelisted(sellOrder.whitelist, msg.sender),
            "INVALID_BUYER"
        );
    }

    function setAllowedCollection(address collection, bool allowed) public onlyOwner {
        allowedCollection[collection] = allowed;

        emit AllowCollection(collection, allowed);
    }

    function setAllowedAsset(address asset, bool allowed) public onlyOwner {
        allowedAsset[asset] = allowed;

        emit AllowAsset(asset, allowed);
    }

    function setFee(uint16 _fee) public onlyOwner {
        require(_fee <= MAX_FEE, "INVALID_FEE_RATE");

        fee = _fee;

        emit UpdatedFee(_fee);
    }

    function withdrawFees(address asset, address recipient) external onlyOwner {
        uint amount = withdrawableFees[asset];
        withdrawableFees[asset] = 0;

        IERC20(asset).safeTransfer(recipient, amount);

        emit WithdrawnFees(asset, amount);
    }

    /// @dev Records a bought sell order. The whitelist is deliberately not stored:
    /// the `boughtSellOrders` getter does not expose it and the contract never reads it
    function _storeBoughtSellOrder(bytes32 sellOrderHash, SellOrder calldata sellOrder) private {
        SellOrder storage bought = boughtSellOrders[sellOrderHash];
        bought.orderHash = sellOrder.orderHash;
        bought.price = sellOrder.price;
        bought.start = sellOrder.start;
        bought.end = sellOrder.end;
        bought.nonce = sellOrder.nonce;
        bought.maker = sellOrder.maker;
        bought.asset = sellOrder.asset;
        bought.isBull = sellOrder.isBull;
    }

    /// @dev Unlike `bulls`, the stored order cannot be reset by a position transfer to address(0)
    function _isMatched(uint contractId) private view returns (bool) {
        return matchedOrders[contractId].maker != address(0);
    }

    /// @dev Records the protocol fees and returns what each side has to pay, fees included
    function _accountFees(Order calldata order) private returns (uint bullPrice, uint bearPrice) {
        uint currentFee = fee;
        uint collateral = order.collateral;
        uint premium = order.premium;

        uint bullFee = (collateral * currentFee) / FEE_DENOMINATOR;
        uint bearFee = (premium * currentFee) / FEE_DENOMINATOR;

        withdrawableFees[order.asset] += bullFee + bearFee;

        bullPrice = collateral + bullFee;
        bearPrice = premium + bearFee;
    }
}
