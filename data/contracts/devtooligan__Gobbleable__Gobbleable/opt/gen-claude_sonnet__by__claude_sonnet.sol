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
            require(goo_.transferFrom(msg.sender, address(this), gooamount), "GOO TRANSFER FAILED");
        }
    }

    function _call(address target, bytes memory data) internal returns (bytes memory) {
        (bool ok, bytes memory ret) = target.call(data);
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        return ret;
    }

    function wrap() external onlyOperator unwrapped {
        address gobblers_ = address(gobblers);
        uint256 id_ = id;
        bytes memory ret = _call(gobblers_, abi.encodeWithSignature("ownerOf(uint256)", id_));
        address newOwner = abi.decode(ret, (address));
        owner = newOwner;

        _call(
            gobblers_,
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", operator, address(this), id_)
        );

        IERC20 goo_ = goo;
        address goostew_ = address(goostew);
        goo_.approve(newOwner, type(uint256).max);
        goo_.approve(goostew_, type(uint256).max);
        goo_.approve(gobblers_, type(uint256).max);

        _call(gobblers_, abi.encodeWithSignature("approve(address,uint256)", goostew_, id_));
    }

    function addGoo(uint256 gooAmount) external onlyOperator {
        _call(address(gobblers), abi.encodeWithSignature("addGoo(uint256)", gooAmount));
    }

    function gobble(address nft, uint256 nftId, bool isERC1155) external onlyOperator {
        _call(
            address(gobblers),
            abi.encodeWithSignature("gobble(uint256,address,uint256,bool)", id, nft, nftId, isERC1155)
        );
    }

    function gooBalance() external view returns (uint256) {
        (bool ok, bytes memory ret) = address(gobblers).staticcall(
            abi.encodeWithSignature("gooBalance(address)", address(this))
        );
        if (!ok) {
            assembly {
                revert(add(ret, 0x20), mload(ret))
            }
        }
        return abi.decode(ret, (uint256));
    }

    function ownerOf(uint256 id_) external returns (address result) {
        if (id_ == id) {
            result = owner;
        }
    }

    function mintFromGoo(uint256 maxPrice, bool useVirtualBalance)
        external
        onlyOperator
        returns (uint256 gobblerId)
    {
        address gobblers_ = address(gobblers);
        bytes memory ret = _call(
            gobblers_,
            abi.encodeWithSignature("mintFromGoo(uint256,bool)", maxPrice, useVirtualBalance)
        );
        gobblerId = abi.decode(ret, (uint256));
        _call(
            gobblers_,
            abi.encodeWithSignature("transferFrom(address,address,uint256)", address(this), owner, gobblerId)
        );
    }

    function removeGoo(uint256 gooAmount) external onlyOperator {
        _call(address(gobblers), abi.encodeWithSignature("removeGoo(uint256)", gooAmount));
    }

    function retrieveGoo(uint256 gooAmount, address to) external onlyOperator {
        require(goo.transfer(to, gooAmount), "GOO TRANSFER FAILED");
    }

    function transferFrom(address from, address to, uint256 id_) external {
        address gobblers_ = address(gobblers);
        require(msg.sender == gobblers_, "ONLY ARTGOBBLERS CAN CALL");
        require(id_ == id && from == operator && to == gobblers_, "ONLY ARTGOBBLERS");
        owner = gobblers_;
        emit Gobbled();
    }

    function gooStewDeposit(uint256 amount)
        external
        onlyOperator
        returns (uint256 gobblerStakingId_, uint32 gobblerSumMultiples, uint256 gooShares)
    {
        if (amount > 0) {
            require(goo.transferFrom(msg.sender, address(this), amount), "GOO TRANSFER FAILED");
        }
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        bytes memory ret = _call(
            address(goostew),
            abi.encodeWithSignature("deposit(uint256[],uint256)", ids, amount)
        );
        (gobblerStakingId_, gobblerSumMultiples, gooShares) = abi.decode(ret, (uint256, uint32, uint256));
        gobblerStakingId = gobblerStakingId_;
    }

    function gooStewRedeemGooShares(uint256 shares) external onlyOperator returns (uint256 gooAmount) {
        bytes memory ret = _call(
            address(goostew),
            abi.encodeWithSignature("redeemGooShares(uint256)", shares)
        );
        gooAmount = abi.decode(ret, (uint256));
    }

    function gooStewRedeemGobbler() external onlyOperator returns (uint256 gooAmount) {
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        bytes memory ret = _call(
            address(goostew),
            abi.encodeWithSignature("redeemGobblers(uint256,uint256[])", gobblerStakingId, ids)
        );
        gooAmount = abi.decode(ret, (uint256));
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
            let ok := call(gas(), target, 0, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}
