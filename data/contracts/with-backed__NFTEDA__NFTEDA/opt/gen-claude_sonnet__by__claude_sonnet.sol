pragma solidity >=0.8.0;

import {ERC721} from "solmate/tokens/ERC721.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeCast} from "v3-core/contracts/libraries/SafeCast.sol";
import {INFTEDA} from "src/interfaces/INFTEDA.sol";
import {EDAPrice} from "src/libraries/EDAPrice.sol";

/// @title NFTEDA
/// @notice Base logic for English Dutch Auctions of NFTs.
/// @dev Inheriting contracts must own the auctioned NFT before starting an auction,
/// and must implement storage for auction start times.
/// Gas note: the only change is that `auctionCurrentPrice` copies the calldata struct to memory once
/// instead of twice. The other paths are left as they were to preserve behavior.
abstract contract NFTEDA is INFTEDA {
    /// @dev An auction with the same ID is already active.
    error AuctionExists();
    /// @dev No active auction exists for the given parameters.
    error InvalidAuction();
    /// @dev The payment received is less than the amount expected.
    error InsufficientPayment(uint256 received, uint256 expected);
    /// @dev The current price exceeds the maximum the buyer is willing to pay.
    error MaxPriceTooLow(uint256 currentPrice, uint256 maxPrice);

    /// @notice Returns the current price of an active auction.
    /// @param auction The parameters of the auction.
    /// @return The current price, in units of the payment asset.
    function auctionCurrentPrice(INFTEDA.Auction calldata auction) public view virtual returns (uint256) {
        // Copy once and reuse for both internal calls.
        INFTEDA.Auction memory auctionCopy = auction;
        uint256 id = auctionID(auctionCopy);
        uint256 startTime = auctionStartTime(id);
        if (startTime == 0) revert InvalidAuction();

        return _auctionCurrentPrice(id, startTime, auctionCopy);
    }

    /// @notice Returns the unique identifier of an auction.
    /// @param auction The parameters of the auction.
    /// @return The hash of the ABI-encoded auction parameters.
    function auctionID(INFTEDA.Auction memory auction) public pure virtual returns (uint256) {
        return uint256(keccak256(abi.encode(auction)));
    }

    /// @notice Returns the start time of an auction, or 0 if it does not exist.
    /// @param id The auction ID.
    function auctionStartTime(uint256 id) public view virtual returns (uint256);

    /// @dev Starts an auction. The NFT must already be held by this contract.
    /// @param auction The parameters of the auction.
    /// @return id The ID of the new auction.
    function _startAuction(INFTEDA.Auction memory auction) internal virtual returns (uint256 id) {
        id = auctionID(auction);
        if (auctionStartTime(id) != 0) revert AuctionExists();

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

    /// @dev Sells the auctioned NFT to `sendTo`, pulling payment from `msg.sender`.
    /// Auction state is cleared before any external call to prevent repeat purchases.
    /// @param auction The parameters of the auction.
    /// @param maxPrice The maximum price the buyer is willing to pay.
    /// @param sendTo The recipient of the NFT.
    /// @return price The price paid.
    function _purchaseNFT(INFTEDA.Auction memory auction, uint256 maxPrice, address sendTo)
        internal
        virtual
        returns (uint256 price)
    {
        uint256 id = auctionID(auction);
        uint256 startTime = auctionStartTime(id);
        if (startTime == 0) revert InvalidAuction();

        price = _auctionCurrentPrice(id, startTime, auction);
        if (price > maxPrice) revert MaxPriceTooLow(price, maxPrice);

        _clearAuctionState(id);

        emit EndAuction(id, price);

        auction.auctionAssetContract.safeTransferFrom(address(this), sendTo, auction.auctionAssetID);

        // Some tokens signal failure by returning false instead of reverting.
        if (!auction.paymentAsset.transferFrom(msg.sender, address(this), price)) {
            revert InsufficientPayment(0, price);
        }
    }

    /// @dev Stores the current block timestamp as the start time of auction `id`.
    function _setAuctionStartTime(uint256 id) internal virtual;

    /// @dev Removes the state of auction `id`.
    function _clearAuctionState(uint256 id) internal virtual;

    /// @dev Computes the price of an auction from its start time and parameters.
    /// @param startTime The timestamp at which the auction started.
    /// @param auction The parameters of the auction.
    /// @return The current price.
    function _auctionCurrentPrice(uint256, uint256 startTime, INFTEDA.Auction memory auction)
        internal
        view
        virtual
        returns (uint256)
    {
        return EDAPrice.currentPrice(
            auction.startPrice,
            block.timestamp - startTime,
            auction.secondsInPeriod,
            auction.perPeriodDecayPercentWad
        );
    }
}
