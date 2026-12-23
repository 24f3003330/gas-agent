pragma solidity 0.8.17;

import {IArtGobblers} from "./IArtGobblers.sol";
import {IGooStew} from "./IGooStew.sol";
import {Operated} from "./Operated.sol";
import {IERC20} from "openzeppelin-contracts/interfaces/IERC20.sol";

contract Gobbleable is Operated {
    // ------------------------------------------------------------------------
    // State variables
    // ------------------------------------------------------------------------
    IArtGobblers public immutable gobblers;
    uint256 public immutable id;
    address public owner;
    IERC20 public immutable goo;
    IGooStew public immutable goostew;
    uint256 public gobblerStakingId;

    // ------------------------------------------------------------------------
    // Errors & Events
    // ------------------------------------------------------------------------
    error InvalidActionForGobbleableGobbler();
    error OnlyArtGobblersCanCall();
    error OnlyArtGobblers();

    event Gobbled();
    event GooMorning();

    // ------------------------------------------------------------------------
    // Modifiers
    // ------------------------------------------------------------------------
    modifier unwrapped() {
        require(owner == address(0), "ALREADY WRAPPED");
        _;
    }

    // ------------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------------
    constructor(
        IERC20 goo_,
        IGooStew goostew_,
        IArtGobblers gobblers_,
        uint256 id_,
        address operator_,
        uint256 gooamount
    ) Operated(operator_) {
        goo = goo_;
        goostew = goostew_;
        gobblers = gobblers_;
        id = id_;

        if (gooamount > 0) {
            require(goo.transferFrom(msg.sender, address(this), gooamount), "Goo transfer failed");
        }
    }

    // ------------------------------------------------------------------------
    // Core functionality
    // ------------------------------------------------------------------------
    function wrap() external onlyOperator unwrapped {
        // 1. Get current owner from ArtGobblers
        address currentOwner = gobblers.ownerOf(id);
        owner = currentOwner;

        // 2. Transfer the Gobbler NFT from operator to this contract
        address op = operator;
        gobblers.safeTransferFrom(op, address(this), id);

        // 3. Approve unlimited Goo spending for owner, goostew, gobblers
        require(goo.approve(owner, type(uint256).max), "Approve owner failed");
        require(goo.approve(address(goostew), type(uint256).max), "Approve goostew failed");
        require(goo.approve(address(gobblers), type(uint256).max), "Approve gobblers failed");

        // 4. Approve the goostew contract to manage this NFT
        gobblers.approve(address(goostew), id);
    }

    function addGoo(uint256 gooAmount) external onlyOperator {
        gobblers.addGoo(gooAmount);
    }

    function gobble(address nft, uint256 nftId, bool isERC1155) external onlyOperator {
        gobblers.gobble(id, nft, nftId, isERC1155);
    }

    function gooBalance() external view returns (uint256) {
        return gobblers.gooBalance(address(this));
    }

    function ownerOf(uint256 id_) external view returns (address) {
        if (id_ == id) {
            return owner;
        }
        return address(0);
    }

    function mintFromGoo(uint256 maxPrice, bool useVirtualBalance) external onlyOperator returns (uint256 gobblerId) {
        gobblerId = gobblers.mintFromGoo(maxPrice, useVirtualBalance);
        gobblers.safeTransferFrom(address(this), owner, gobblerId);
    }

    function removeGoo(uint256 gooAmount) external onlyOperator {
        gobblers.removeGoo(gooAmount);
    }

    function retrieveGoo(uint256 gooAmount, address to) external onlyOperator {
        require(goo.transfer(to, gooAmount), "Goo transfer failed");
    }

    // ------------------------------------------------------------------------
    // Transfer hook called by ArtGobblers during a gobble
    // ------------------------------------------------------------------------
    function transferFrom(address from, address to, uint256 id_) external {
        if (msg.sender != address(gobblers)) revert OnlyArtGobblersCanCall();
        if (id_ != id || from != operator || to != address(gobblers)) revert OnlyArtGobblers();

        owner = address(gobblers);
        emit Gobbled();
    }

    // ------------------------------------------------------------------------
    // GooStew interactions
    // ------------------------------------------------------------------------
    function gooStewDeposit(uint256 amount)
        external
        onlyOperator
        returns (
            uint256 gobblerStakingId_,
            uint32 gobblerSumMultiples,
            uint256 gooShares
        )
    {
        if (amount > 0) {
            require(goo.transferFrom(msg.sender, address(this), amount), "Goo transfer failed");
        }

        uint256[] memory ids = new uint256[](1);
        ids[0] = id;

        (gobblerStakingId_, gobblerSumMultiples, gooShares) = goostew.deposit(ids, amount);
        gobblerStakingId = gobblerStakingId_;
    }

    function gooStewRedeemGooShares(uint256 shares) external onlyOperator returns (uint256 gooAmount) {
        gooAmount = goostew.redeemGooShares(shares);
    }

    function gooStewRedeemGobbler() external onlyOperator returns (uint256 gooAmount) {
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        gooAmount = goostew.redeemGobblers(gobblerStakingId, ids);
    }

    // ------------------------------------------------------------------------
    // Disabled ERC721 functions
    // ------------------------------------------------------------------------
    function approve(address, uint256) external {
        revert InvalidActionForGobbleableGobbler();
    }

    function gobble(
        uint256,
        address,
        uint256,
        bool
    ) external {
        revert InvalidActionForGobbleableGobbler();
    }

    function safeTransferFrom(
        address,
        address,
        uint256,
        bytes memory
    ) external {
        revert InvalidActionForGobbleableGobbler();
    }

    function setApprovalForAll(address, bool) external {
        revert InvalidActionForGobbleableGobbler();
    }

    function safeTransferFrom(address, address, uint256) external {
        revert InvalidActionForGobbleableGobbler();
    }

    // ------------------------------------------------------------------------
    // ERC721 Receiver
    // ------------------------------------------------------------------------
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    // ------------------------------------------------------------------------
    // Fallback proxy to ArtGobblers
    // ------------------------------------------------------------------------
    fallback() external payable {
        (bool success, bytes memory data) = address(gobblers).call(msg.data);
        require(success, "FALLBACK CALL FAILED");
        assembly {
            return(add(data, 32), mload(data))
        }
    }

    receive() external payable {}
}
