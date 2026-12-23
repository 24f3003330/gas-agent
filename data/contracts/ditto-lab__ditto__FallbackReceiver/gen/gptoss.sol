pragma solidity ^0.8.4;

import {ERC721, ERC721TokenReceiver} from "@rari-capital/solmate/src/tokens/ERC721.sol";
import {ERC1155, ERC1155TokenReceiver} from "@rari-capital/solmate/src/tokens/ERC1155.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ERC1155D} from "./ERC1155D.sol";
import {ERC20} from "@rari-capital/solmate/src/utils/SafeTransferLib.sol";

interface IDittoMachine {
    function bumpSubsidy(address nft, uint id, address ERC20Contract, bool floor, uint128 amount) external;
}

contract FallbackReceiver is ERC721TokenReceiver, ERC1155TokenReceiver {
    // Events
    event Received721(address nft, uint id, address owner, address token, uint index);
    event Received1155(address nft, uint id, address owner, address token, uint index);

    // State
    address public immutable ditto;
    mapping(bytes32 => uint) public claimDeadline; // public getter

    // Constructor
    constructor(address _ditto) {
        ditto = _ditto;
    }

    // ---------- ERC721 Receiver ----------
    function onERC721Received(
        address,
        address from,
        uint id,
        bytes calldata data
    ) external override returns (bytes4) {
        // Must be sent from the authorized Ditto machine
        if (from != ditto) revert();

        // Decode expected payload
        (address owner, bool /*floor*/, uint /*unusedUint*/, address ERC20Contract, uint128 /*unusedAmount*/, uint index) =
            abi.decode(data, (address, bool, uint, address, uint128, uint));

        // Compute unique key
        bytes32 key = keccak256(abi.encodePacked(msg.sender, id, owner, ERC20Contract, index));

        // Set claim deadline (7 days)
        claimDeadline[key] = block.timestamp + 7 days;

        emit Received721(msg.sender, id, owner, ERC20Contract, index);

        return this.onERC721Received.selector;
    }

    // ---------- ERC1155 Receiver ----------
    function onERC1155Received(
        address,
        address from,
        uint id,
        uint amount,
        bytes calldata data
    ) external override returns (bytes4) {
        // Only single-unit transfers are accepted
        if (amount != 1) revert();

        // Must be sent from the authorized Ditto machine
        if (from != ditto) revert();

        // Decode expected payload
        (address owner, bool /*floor*/, uint /*unusedUint*/, address ERC20Contract, uint128 /*unusedAmount*/, uint index) =
            abi.decode(data, (address, bool, uint, address, uint128, uint));

        // Compute unique key
        bytes32 key = keccak256(abi.encodePacked(msg.sender, id, owner, ERC20Contract, index));

        // Set claim deadline (7 days)
        claimDeadline[key] = block.timestamp + 7 days;

        emit Received1155(msg.sender, id, owner, ERC20Contract, index);

        return this.onERC1155Received.selector;
    }

    // ---------- Claim ----------
    function claim(
        address nft,
        uint id,
        bool isERC721,
        address owner,
        address ERC20Contract,
        uint index
    ) external {
        bytes32 key = keccak256(abi.encodePacked(nft, id, owner, ERC20Contract, index));

        // Deadline must be in the future
        if (claimDeadline[key] == 0 || claimDeadline[key] <= block.timestamp) revert("C");

        // Remove deadline entry
        delete claimDeadline[key];

        if (isERC721) {
            ERC721(nft).safeTransferFrom(address(this), owner, id);
        } else {
            ERC1155(nft).safeTransferFrom(address(this), owner, id, 1, "");
        }
    }

    // ---------- Sell ----------
    function sell(
        address nft,
        uint id,
        bool isERC721,
        address owner,
        address ERC20Contract,
        uint index
    ) external {
        bytes32 key = keccak256(abi.encodePacked(nft, id, owner, ERC20Contract, index));

        // Deadline must have passed
        if (claimDeadline[key] == 0 || claimDeadline[key] > block.timestamp) revert();

        // Remove deadline entry
        delete claimDeadline[key];

        // Prepare data payload for the Ditto machine
        bytes memory sellData = abi.encode(ERC20Contract, false);

        // Transfer the NFT back to the Ditto machine
        if (isERC721) {
            ERC721(nft).safeTransferFrom(address(this), ditto, id, sellData);
        } else {
            ERC1155(nft).safeTransferFrom(address(this), ditto, id, 1, sellData);
        }

        // Determine the ERC20 balance received from the Ditto machine
        uint256 bal = ERC20(ERC20Contract).balanceOf(address(this));
        uint128 bal128 = SafeCast.toUint128(bal); // reverts on overflow

        // Approve Ditto to pull the ERC20 tokens
        ERC20(ERC20Contract).approve(ditto, 0);
        ERC20(ERC20Contract).approve(ditto, bal);

        // Notify Ditto of the subsidy
        IDittoMachine(ditto).bumpSubsidy(nft, id, ERC20Contract, false, bal128);
    }
}
