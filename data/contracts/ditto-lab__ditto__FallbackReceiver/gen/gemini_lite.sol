pragma solidity ^0.8.4;

import {ERC721, ERC721TokenReceiver} from "@rari-capital/solmate/src/tokens/ERC721.sol";
import {ERC1155, ERC1155TokenReceiver} from "@rari-capital/solmate/src/tokens/ERC1155.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ERC1155D} from "./ERC1155D.sol";
import {ERC20} from "@rari-capital/solmate/src/utils/SafeTransferLib.sol";

interface IDittoMachine {
    function bumpSubsidy(address nft, uint id, address ERC20Contract, bool floor, uint128 amount) external;
}

contract FallbackReceiver {
    event Received721(address nft, uint id, address owner, address token, uint index);
    event Received1155(address nft, uint id, address owner, address token, uint index);

    mapping(bytes32 => uint) public claimDeadline;

    IDittoMachine public immutable ditto;

    constructor(address _ditto) {
        ditto = IDittoMachine(_ditto);
    }

    function onERC721Received(
        address,
        address from,
        uint id,
        bytes calldata data
    ) external returns (bytes4) {
        if (from != address(ditto)) {
            revert();
        }

        (
            address owner,
            ,
            ,
            address ERC20Contract,
            ,
            uint index
        ) = abi.decode(data, (address, bool, uint, address, uint128, uint));

        bytes32 key = keccak256(abi.encodePacked(msg.sender, id, owner, ERC20Contract, index));
        claimDeadline[key] = block.timestamp + 7 days;

        emit Received721(msg.sender, id, owner, ERC20Contract, index);

        return ERC721TokenReceiver.onERC721Received.selector;
    }

    function onERC1155Received(
        address,
        address from,
        uint id,
        uint amount,
        bytes calldata data
    ) external returns (bytes4) {
        if (amount != 1) {
            revert();
        }
        if (from != address(ditto)) {
            revert();
        }

        (
            address owner,
            ,
            ,
            address ERC20Contract,
            ,
            uint index
        ) = abi.decode(data, (address, bool, uint, address, uint128, uint));

        bytes32 key = keccak256(abi.encodePacked(msg.sender, id, owner, ERC20Contract, index));
        claimDeadline[key] = block.timestamp + 7 days;

        emit Received1155(msg.sender, id, owner, ERC20Contract, index);

        return ERC1155TokenReceiver.onERC1155Received.selector;
    }

    function claim(
        address nft,
        uint id,
        bool isERC721,
        address owner,
        address ERC20Contract,
        uint index
    ) external {
        bytes32 key = keccak256(abi.encodePacked(nft, id, owner, ERC20Contract, index));
        if (claimDeadline[key] <= block.timestamp) {
            revert("C");
        }

        delete claimDeadline[key];

        if (isERC721) {
            ERC721(nft).safeTransferFrom(address(this), owner, id);
        } else {
            ERC1155(nft).safeTransferFrom(address(this), owner, id, 1, "");
        }
    }

    function sell(
        address nft,
        uint id,
        bool isERC721,
        address owner,
        address ERC20Contract,
        uint index
    ) external {
        bytes32 key = keccak256(abi.encodePacked(nft, id, owner, ERC20Contract, index));
        if (claimDeadline[key] > block.timestamp) {
            revert();
        }

        delete claimDeadline[key];

        bytes memory transferData = abi.encode(ERC20Contract, false);

        if (isERC721) {
            ERC721(nft).safeTransferFrom(address(this), address(ditto), id, transferData);
        } else {
            ERC1155(nft).safeTransferFrom(address(this), address(ditto), id, 1, transferData);
        }

        uint256 balance = ERC20(ERC20Contract).balanceOf(address(this));
        uint128 amount = SafeCast.toUint128(balance);

        ERC20(ERC20Contract).approve(address(ditto), 0);
        ERC20(ERC20Contract).approve(address(ditto), balance);

        ditto.bumpSubsidy(nft, id, ERC20Contract, false, amount);
    }
}
