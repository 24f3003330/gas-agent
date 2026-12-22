pragma solidity >=0.8.0;

import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";
import {INFTEDA} from "src/interfaces/INFTEDA.sol";
import {NFTEDA} from "src/NFTEDA.sol";

contract NFTEDAStarterIncentive is NFTEDA {
    struct AuctionState {
        uint96 startTime;
        address starter;
    }

    uint256 public auctionCreatorDiscountPercentWad;
    uint256 internal _pricePercentAfterDiscount;
    mapping(uint256 => AuctionState) public auctionState;

    constructor(uint256 _auctionCreatorDiscountPercentWad) {
        _setCreatorDiscount(_auctionCreatorDiscountPercentWad);
    }

    /// @inheritdoc NFTEDA
    function auctionStartTime(uint256 id) public view virtual override returns (uint256) {
        return uint256(auctionState[id].startTime);
    }

    /// @inheritdoc NFTEDA
    function _setAuctionStartTime(uint256 id) internal virtual override {
        // block.timestamp fits into uint96, unchecked saves a redundant overflow check
        unchecked {
            auctionState[id] = AuctionState({
                startTime: uint96(block.timestamp),
                starter: msg.sender
            });
        }
    }

    /// @inheritdoc NFTEDA
    function _clearAuctionState(uint256 id) internal virtual override {
        delete auctionState[id];
    }

    /// @inheritdoc NFTEDA
    function _auctionCurrentPrice(
        uint256 id,
        uint256 startTime,
        INFTEDA.Auction memory auction
    ) internal view virtual override returns (uint256) {
        uint256 basePrice = super._auctionCurrentPrice(id, startTime, auction);
        AuctionState storage aState = auctionState[id];
        if (msg.sender == aState.starter) {
            // Apply creator discount (price multiplied by (1 - discountPercent))
            return FixedPointMathLib.mulWadUp(basePrice, _pricePercentAfterDiscount);
        }
        return basePrice;
    }

    /// @dev Sets the creator discount and calculates the price multiplier.
    function _setCreatorDiscount(uint256 _auctionCreatorDiscountPercentWad) internal virtual {
        // This will revert automatically if _auctionCreatorDiscountPercentWad > 1e18
        auctionCreatorDiscountPercentWad = _auctionCreatorDiscountPercentWad;
        _pricePercentAfterDiscount = FixedPointMathLib.WAD - _auctionCreatorDiscountPercentWad;
    }
}
