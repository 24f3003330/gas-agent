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

    function auctionStartTime(uint256 id) public view virtual override returns (uint256) {
        return uint256(auctionState[id].startTime);
    }

    function _setAuctionStartTime(uint256 id) internal virtual override {
        auctionState[id] = AuctionState({
            startTime: uint96(block.timestamp),
            starter: msg.sender
        });
    }

    function _clearAuctionState(uint256 id) internal virtual override {
        delete auctionState[id];
    }

    function _auctionCurrentPrice(
        uint256 id,
        uint256 startTime,
        INFTEDA.Auction memory auction
    ) internal view virtual override returns (uint256) {
        uint256 basePrice = super._auctionCurrentPrice(id, startTime, auction);
        
        if (msg.sender == auctionState[id].starter) {
            return FixedPointMathLib.mulWadUp(basePrice, _pricePercentAfterDiscount);
        }

        return basePrice;
    }

    function _setCreatorDiscount(uint256 _auctionCreatorDiscountPercentWad) internal virtual {
        auctionCreatorDiscountPercentWad = _auctionCreatorDiscountPercentWad;
        _pricePercentAfterDiscount = FixedPointMathLib.WAD - _auctionCreatorDiscountPercentWad;
    }
}
