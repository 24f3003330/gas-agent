// SPDX-License-Identifier: MIT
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

    uint256 internal constant CLAIM_WINDOW = 7 days;

    address internal immutable ditto;

    mapping(bytes32 => uint) public claimDeadline;

    constructor(address _ditto) {
        ditto = _ditto;
    }

    function onERC721Received(
        address,
        address from,
        uint id,
        bytes calldata data
    ) external returns (bytes4) {
        require(from == ditto);

        (address owner, , , address ERC20Contract, , uint256 index) =
            abi.decode(data, (address, bool, uint256, address, uint128, uint256));

        bytes32 key = _key(msg.sender, id, owner, ERC20Contract, index);
        claimDeadline[key] = block.timestamp + CLAIM_WINDOW;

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
        require(amount == 1);
        require(from == ditto);

        (address owner, , , address ERC20Contract, , uint256 index) =
            abi.decode(data, (address, bool, uint256, address, uint128, uint256));

        bytes32 key = _key(msg.sender, id, owner, ERC20Contract, index);
        claimDeadline[key] = block.timestamp + CLAIM_WINDOW;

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
        bytes32 key = _key(nft, id, owner, ERC20Contract, index);
        require(claimDeadline[key] > block.timestamp, "C");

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
        bytes32 key = _key(nft, id, owner, ERC20Contract, index);
        require(claimDeadline[key] < block.timestamp);

        delete claimDeadline[key];

        bytes memory data = abi.encode(ERC20Contract, false);
        if (isERC721) {
            ERC721(nft).safeTransferFrom(address(this), ditto, id, data);
        } else {
            ERC1155(nft).safeTransferFrom(address(this), ditto, id, 1, data);
        }

        uint256 balance = ERC20(ERC20Contract).balanceOf(address(this));
        uint128 amount = SafeCast.toUint128(balance);

        ERC20(ERC20Contract).approve(ditto, 0);
        ERC20(ERC20Contract).approve(ditto, balance);

        IDittoMachine(ditto).bumpSubsidy(nft, id, ERC20Contract, false, amount);
    }

    function _key(
        address nft,
        uint256 id,
        address owner,
        address ERC20Contract,
        uint256 index
    ) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(nft, id, owner, ERC20Contract, index));
    }
}
