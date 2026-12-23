pragma solidity 0.8.17;

import {IArtGobblers} from "./IArtGobblers.sol";
import {IGooStew} from "./IGooStew.sol";
import {Operated} from "./Operated.sol";
import {IERC20} from "openzeppelin-contracts/interfaces/IERC20.sol";

contract Gobbleable is Operated {
    IArtGobblers public immutable gobblers;
    uint256 public immutable id;
    address public owner;
    IERC20 public immutable goo;
    IGooStew public immutable goostew;
    uint256 public gobblerStakingId;

    error InvalidActionForGobbleableGobbler();

    event Gobbled();
    event GooMorning();

    modifier unwrapped() {
        require(owner == address(0), "ALREADY WRAPPED");
        _;
    }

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
            bool success = goo_.transferFrom(msg.sender, address(this), gooamount);
            require(success, "Goo transfer failed");
        }
    }

    function wrap() external onlyOperator unwrapped {
        owner = gobblers.ownerOf(id);
        gobblers.safeTransferFrom(msg.sender, address(this), id);

        goo.approve(owner, type(uint256).max);
        goo.approve(address(goostew), type(uint256).max);
        goo.approve(address(gobblers), type(uint256).max);
        gobblers.approve(address(goostew), id);
    }

    function addGoo(uint256 gooAmount) external onlyOperator {
        gobblers.addGoo(id, gooAmount);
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
        gobblers.removeGoo(id, gooAmount);
    }

    function retrieveGoo(uint256 gooAmount, address to) external onlyOperator {
        bool success = goo.transfer(to, gooAmount);
        require(success, "Goo transfer failed");
    }

    function transferFrom(address from, address to, uint256 id_) external {
        require(msg.sender == address(gobblers), "ONLY ARTGOBBLERS CAN CALL");
        require(id_ == id && from == operator && to == address(gobblers), "ONLY ARTGOBBLERS");
        owner = address(gobblers);
        emit Gobbled();
    }

    function gooStewDeposit(uint256 amount)
        external
        onlyOperator
        returns (uint256 gobblerStakingId_, uint32 gobblerSumMultiples, uint256 gooShares)
    {
        if (amount > 0) {
            bool success = goo.transferFrom(msg.sender, address(this), amount);
            require(success, "Goo transfer failed");
        }

        uint256[] memory gobblerIds = new uint256[](1);
        gobblerIds[0] = id;

        (gobblerStakingId_, gobblerSumMultiples, gooShares) = goostew.deposit(gobblerIds, amount);
        gobblerStakingId = gobblerStakingId_;
    }

    function gooStewRedeemGooShares(uint256 shares) external onlyOperator returns (uint256 gooAmount) {
        gooAmount = goostew.redeemGooShares(shares);
    }

    function gooStewRedeemGobbler() external onlyOperator returns (uint256 gooAmount) {
        uint256[] memory gobblerIds = new uint256[](1);
        gobblerIds[0] = id;
        gooAmount = goostew.redeemGobblers(gobblerStakingId, gobblerIds);
        gobblerStakingId = 0;
    }

    function approve(address, uint256) external pure {
        revert InvalidActionForGobbleableGobbler();
    }

    function gobble(uint256, address, uint256, bool) external pure {
        revert InvalidActionForGobbleableGobbler();
    }

    function safeTransferFrom(address, address, uint256, bytes memory) external pure {
        revert InvalidActionForGobbleableGobbler();
    }

    function setApprovalForAll(address, bool) external pure {
        revert InvalidActionForGobbleableGobbler();
    }

    function safeTransferFrom(address, address, uint256) external pure {
        revert InvalidActionForGobbleableGobbler();
    }

    function onERC721Received(address, address, uint256, bytes calldata) external virtual returns (bytes4) {
        return this.onERC721Received.selector;
    }

    fallback() external {
        address target = address(gobblers);
        assembly {
            calldatacopy(0, 0, calldatasize())
            let result := delegatecall(gas(), target, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}
