pragma solidity >=0.8.0;

import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";
import {INFTEDA} from "src/interfaces/INFTEDA.sol";
import {NFTEDA} from "src/NFTEDA.sol";

/// @title NFTEDAStarterIncentive
/// @notice Extends the NFTEDA Dutch auction so that the account which started an auction
///         can buy the NFT at a discount to the current auction price.
contract NFTEDAStarterIncentive is NFTEDA {
    /// @notice State recorded for each auction
    struct AuctionState {
        /// @dev Timestamp at which the auction started
        uint96 startTime;
        /// @dev Account which started the auction and receives the discount
        address starter;
    }

    /// @notice The discount given to the auction creator, in WAD (1e18 = 100%)
    uint256 public auctionCreatorDiscountPercentWad;

    /// @dev The fraction of the price paid by the auction creator, in WAD
    uint256 internal _pricePercentAfterDiscount;

    /// @notice Auction state by auction id
    mapping(uint256 => AuctionState) public auctionState;

    /// @param _auctionCreatorDiscountPercentWad The creator discount, in WAD. Must not exceed 1e18.
    constructor(uint256 _auctionCreatorDiscountPercentWad) {
        _setCreatorDiscount(_auctionCreatorDiscountPercentWad);
    }

    /// @notice Returns the start time of an auction, or 0 if the auction does not exist
    /// @param id The auction id
    function auctionStartTime(uint256 id) public view virtual override returns (uint256) {
        return auctionState[id].startTime;
    }

    /// @dev Records the current time and the caller as the starter of auction `id`
    function _setAuctionStartTime(uint256 id) internal virtual override {
        auctionState[id] = AuctionState({startTime: uint96(block.timestamp), starter: msg.sender});
    }

    /// @dev Deletes the state of auction `id`
    function _clearAuctionState(uint256 id) internal virtual override {
        delete auctionState[id];
    }

    /// @dev Returns the current auction price, discounted (rounding up) if the caller is the starter
    function _auctionCurrentPrice(uint256 id, uint256 startTime, INFTEDA.Auction memory auction)
        internal
        view
        virtual
        override
        returns (uint256)
    {
        uint256 price = super._auctionCurrentPrice(id, startTime, auction);

        if (msg.sender == auctionState[id].starter) {
            price = FixedPointMathLib.mulWadUp(price, _pricePercentAfterDiscount);
        }

        return price;
    }

    /// @dev Sets the creator discount. Reverts on underflow if the discount exceeds 1e18.
    function _setCreatorDiscount(uint256 _auctionCreatorDiscountPercentWad) internal virtual {
        auctionCreatorDiscountPercentWad = _auctionCreatorDiscountPercentWad;
        _pricePercentAfterDiscount = FixedPointMathLib.WAD - _auctionCreatorDiscountPercentWad;
    }
}
