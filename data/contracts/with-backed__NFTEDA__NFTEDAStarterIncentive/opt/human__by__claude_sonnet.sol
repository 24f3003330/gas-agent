// SPDX-License-Identifier: MIT
pragma solidity >=0.8.0;

import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";

import {INFTEDA} from "src/interfaces/INFTEDA.sol";
import {NFTEDA} from "src/NFTEDA.sol";

contract NFTEDAStarterIncentive is NFTEDA {
    struct AuctionState {
        uint96 startTime;
        address starter;
    }

    /// @notice The percent discount the creator of an auction should
    /// receive, compared to the current price
    /// 1e18 = 100%
    uint256 public auctionCreatorDiscountPercentWad;
    uint256 internal _pricePercentAfterDiscount;

    mapping(uint256 => AuctionState) public auctionState;

    constructor(uint256 _auctionCreatorDiscountPercentWad) {
        _setCreatorDiscount(_auctionCreatorDiscountPercentWad);
    }

    function auctionStartTime(uint256 id) public view virtual override returns (uint256) {
        return auctionState[id].startTime;
    }

    function _setAuctionStartTime(uint256 id) internal virtual override {
        AuctionState storage state = auctionState[id];
        // Write both packed fields with a single SSTORE:
        // startTime occupies the low 96 bits, starter the high 160 bits.
        // The shift discards nothing from the address, and the timestamp is truncated to uint96.
        assembly {
            sstore(state.slot, or(shl(96, caller()), and(timestamp(), 0xffffffffffffffffffffffff)))
        }
    }

    function _clearAuctionState(uint256 id) internal virtual override {
        AuctionState storage state = auctionState[id];
        // The struct occupies exactly one slot.
        assembly {
            sstore(state.slot, 0)
        }
    }

    function _auctionCurrentPrice(uint256 id, uint256 startTime, INFTEDA.Auction memory auction)
        internal
        view
        virtual
        override
        returns (uint256 price)
    {
        price = super._auctionCurrentPrice(id, startTime, auction);

        if (msg.sender == auctionState[id].starter) {
            price = FixedPointMathLib.mulWadUp(price, _pricePercentAfterDiscount);
        }
    }

    function _setCreatorDiscount(uint256 _auctionCreatorDiscountPercentWad) internal virtual {
        auctionCreatorDiscountPercentWad = _auctionCreatorDiscountPercentWad;
        _pricePercentAfterDiscount = FixedPointMathLib.WAD - _auctionCreatorDiscountPercentWad;
    }
}
