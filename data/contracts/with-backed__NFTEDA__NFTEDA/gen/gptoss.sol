pragma solidity >=0.8.0;

import {ERC721} from "solmate/tokens/ERC721.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeCast} from "v3-core/contracts/libraries/SafeCast.sol";
import {INFTEDA} from "src/interfaces/INFTEDA.sol";
import {EDAPrice} from "src/libraries/EDAPrice.sol";

/// @title Abstract NFT English Dutch Auction Base
/// @notice Implements core EDA logic; concrete contracts must provide storage handling.
abstract contract NFTEDA is INFTEDA {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/
    error AuctionExists();
    error InvalidAuction();
    error InsufficientPayment(uint256 received, uint256 expected);
    error MaxPriceTooLow(uint256 currentPrice, uint256 maxPrice);

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/
    event StartAuction(
        uint256 indexed id,
        uint256 auctionAssetID,
        address auctionAssetContract,
        address nftOwner,
        uint256 perPeriodDecayPercentWad,
        uint256 secondsInPeriod,
        uint256 startPrice,
        address paymentAsset
    );

    event EndAuction(uint256 indexed id, uint256 price);

    /*//////////////////////////////////////////////////////////////
                         PUBLIC / EXTERNAL VIEW
    //////////////////////////////////////////////////////////////*/

    /// @notice Returns the current price of an auction.
    function auctionCurrentPrice(INFTEDA.Auction calldata auction)
        public
        view
        virtual
        returns (uint256)
    {
        uint256 id = auctionID(auction);
        uint256 startTime = _auctionStartTime(id);
        if (startTime == 0) revert InvalidAuction();

        return _auctionCurrentPrice(id, startTime, auction);
    }

    /// @notice Derives a deterministic ID for an auction.
    function auctionID(INFTEDA.Auction memory auction)
        public
        pure
        virtual
        returns (uint256)
    {
        return uint256(keccak256(abi.encode(auction)));
    }

    /// @notice Returns the stored start timestamp for a given auction ID.
    function auctionStartTime(uint256 id)
        public
        view
        virtual
        returns (uint256)
    {
        return _auctionStartTime(id);
    }

    /*//////////////////////////////////////////////////////////////
                         INTERNAL CORE LOGIC
    //////////////////////////////////////////////////////////////*/

    /// @notice Starts a new auction, storing its start time and emitting an event.
    function _startAuction(INFTEDA.Auction memory auction)
        internal
        virtual
        returns (uint256 id)
    {
        id = auctionID(auction);
        if (_auctionStartTime(id) != 0) revert AuctionExists();

        // store start time
        _setAuctionStartTime(id);

        emit StartAuction(
            id,
            auction.auctionAssetID,
            auction.auctionAssetContract,
            auction.nftOwner,
            auction.perPeriodDecayPercentWad,
            auction.secondsInPeriod,
            auction.startPrice,
            auction.paymentAsset
        );
    }

    /// @notice Purchases the NFT from an active auction.
    function _purchaseNFT(
        INFTEDA.Auction memory auction,
        uint256 maxPrice,
        address sendTo
    ) internal virtual returns (uint256 price) {
        uint256 id = auctionID(auction);
        uint256 startTime = _auctionStartTime(id);
        if (startTime == 0) revert InvalidAuction();

        price = _auctionCurrentPrice(id, startTime, auction);
        if (price > maxPrice) revert MaxPriceTooLow(price, maxPrice);

        // Pull payment
        bool paid = ERC20(auction.paymentAsset).transferFrom(
            msg.sender,
            address(this),
            price
        );
        if (!paid) revert InsufficientPayment(0, price);

        // Transfer NFT
        ERC721(auction.auctionAssetContract).safeTransferFrom(
            address(this),
            sendTo,
            auction.auctionAssetID
        );

        // Clean up auction state
        _clearAuctionState(id);

        emit EndAuction(id, price);
    }

    /// @notice Calculates the current price using the EDAPrice library.
    function _auctionCurrentPrice(
        uint256 id,
        uint256 startTime,
        INFTEDA.Auction memory auction
    ) internal view virtual returns (uint256) {
        uint256 elapsed = block.timestamp - startTime;
        return
            EDAPrice.currentPrice(
                auction.startPrice,
                elapsed,
                auction.secondsInPeriod,
                auction.perPeriodDecayPercentWad
            );
    }

    /*//////////////////////////////////////////////////////////////
                     ABSTRACT INTERNAL STATE HANDLERS
    //////////////////////////////////////////////////////////////*/

    /// @notice Stores the current block timestamp as the start time for `id`.
    function _setAuctionStartTime(uint256 id) internal virtual;

    /// @notice Clears all stored state for the auction `id`.
    function _clearAuctionState(uint256 id) internal virtual;

    /// @notice Retrieves the stored start time for an auction `id`.
    function _auctionStartTime(uint256 id)
        internal
        view
        virtual
        returns (uint256);
}
