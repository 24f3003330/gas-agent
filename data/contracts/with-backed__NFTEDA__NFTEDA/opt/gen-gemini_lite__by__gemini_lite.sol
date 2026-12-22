pragma solidity >=0.8.0;

import {ERC721} from "solmate/tokens/ERC721.sol";
import {ERC20} from "solmate/tokens/ERC20.sol";
import {SafeCast} from "v3-core/contracts/libraries/SafeCast.sol";
import {INFTEDA} from "src/interfaces/INFTEDA.sol";
import {EDAPrice} from "src/libraries/EDAPrice.sol";

abstract contract NFTEDA is INFTEDA {
    error AuctionExists();
    error InvalidAuction();
    error InsufficientPayment(uint256 received, uint256 expected);
    error MaxPriceTooLow(uint256 currentPrice, uint256 maxPrice);

    function auctionCurrentPrice(INFTEDA.Auction calldata auction) public view virtual returns (uint256) {
        uint256 id = auctionID(auction);
        uint256 startTime = auctionStartTime(id);
        if (startTime == 0) {
            revert InvalidAuction();
        }
        return _auctionCurrentPrice(id, startTime, auction);
    }

    function auctionID(INFTEDA.Auction memory auction) public pure virtual returns (uint256) {
        return uint256(keccak256(abi.encode(auction)));
    }

    function auctionStartTime(uint256 id) public view virtual returns (uint256);

    function _startAuction(INFTEDA.Auction memory auction) internal virtual returns (uint256 id) {
        id = uint256(keccak256(abi.encode(auction)));
        if (auctionStartTime(id) != 0) {
            revert AuctionExists();
        }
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

    function _purchaseNFT(INFTEDA.Auction memory auction, uint256 maxPrice, address sendTo) internal virtual returns (uint256 price) {
        uint256 id = uint256(keccak256(abi.encode(auction)));
        uint256 startTime = auctionStartTime(id);
        if (startTime == 0) {
            revert InvalidAuction();
        }

        price = _auctionCurrentPrice(id, startTime, auction);

        if (price > maxPrice) {
            revert MaxPriceTooLow(price, maxPrice);
        }

        _clearAuctionState(id);

        // Transfer payment from msg.sender to this contract
        bool success = ERC20(auction.paymentAsset).transferFrom(msg.sender, address(this), price);
        if (!success) {
            revert InsufficientPayment(0, price);
        }

        // Transfer NFT to sendTo
        ERC721(auction.auctionAssetContract).safeTransferFrom(address(this), sendTo, auction.auctionAssetID);

        emit EndAuction(id, price);
    }

    function _setAuctionStartTime(uint256 id) internal virtual;

    function _clearAuctionState(uint256 id) internal virtual;

    function _auctionCurrentPrice(uint256 id, uint256 startTime, INFTEDA.Auction memory auction) internal view virtual returns (uint256) {
        id; // silence unused parameter warning
        return EDAPrice.currentPrice(
            auction.startPrice,
            block.timestamp - startTime,
            auction.secondsInPeriod,
            auction.perPeriodDecayPercentWad
        );
    }
}
