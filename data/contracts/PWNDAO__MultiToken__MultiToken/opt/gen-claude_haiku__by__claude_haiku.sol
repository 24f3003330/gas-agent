pragma solidity ^0.8.0;
import "openzeppelin-contracts/contracts/interfaces/IERC20.sol";
import "openzeppelin-contracts/contracts/interfaces/IERC721.sol";
import "openzeppelin-contracts/contracts/interfaces/IERC1155.sol";
import "openzeppelin-contracts/contracts/token/ERC20/extensions/draft-IERC20Permit.sol";
import "./interfaces/ICryptoKitties.sol";

library MultiToken {
    enum Category { ERC20, ERC721, ERC1155, CryptoKitties }
    struct Asset { Category category; address assetAddress; uint256 id; uint256 amount; }

    /// @dev Mask for the lower 255 bits of a value (used for compact signature `s`).
    uint256 private constant LOWER_255_MASK = (uint256(1) << 255) - 1;

    /// @dev Precomputed selectors (avoids runtime keccak hashing of signature strings).
    bytes4 private constant TRANSFER_SELECTOR = bytes4(keccak256("transfer(address,uint256)"));
    bytes4 private constant TRANSFER_FROM_SELECTOR = bytes4(keccak256("transferFrom(address,address,uint256)"));
    bytes4 private constant SAFE_TRANSFER_FROM_721_SELECTOR =
        bytes4(keccak256("safeTransferFrom(address,address,uint256,bytes)"));
    bytes4 private constant SAFE_TRANSFER_FROM_1155_SELECTOR =
        bytes4(keccak256("safeTransferFrom(address,address,uint256,uint256,bytes)"));

    function transferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, false);
    }

    function safeTransferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, true);
    }

    function _transferAssetFrom(Asset memory asset, address source, address dest, bool isSafe) private {
        Category category = asset.category;
        if (category == Category.ERC20) {
            bool success;
            if (source == address(this)) {
                success = IERC20(asset.assetAddress).transfer(dest, asset.amount);
            } else {
                success = IERC20(asset.assetAddress).transferFrom(source, dest, asset.amount);
            }
            require(
                success,
                isSafe ? "MultiToken: ERC20 transferFrom failed" : "MultiToken: ERC20 transfer failed"
            );
        } else if (category == Category.ERC721) {
            if (isSafe) {
                IERC721(asset.assetAddress).safeTransferFrom(source, dest, asset.id, "");
            } else {
                IERC721(asset.assetAddress).transferFrom(source, dest, asset.id);
            }
        } else if (category == Category.ERC1155) {
            uint256 amount = asset.amount != 0 ? asset.amount : 1;
            IERC1155(asset.assetAddress).safeTransferFrom(source, dest, asset.id, amount, "");
        } else if (category == Category.CryptoKitties) {
            ICryptoKitties(asset.assetAddress).transferFrom(source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function transferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender
    ) internal pure returns (bytes memory) {
        return _transferAssetFromCalldata(asset, source, dest, fromSender, false);
    }

    function safeTransferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender
    ) internal pure returns (bytes memory) {
        return _transferAssetFromCalldata(asset, source, dest, fromSender, true);
    }

    function _transferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender,
        bool isSafe
    ) private pure returns (bytes memory) {
        Category category = asset.category;
        if (category == Category.ERC20) {
            if (fromSender) {
                return abi.encodeWithSelector(TRANSFER_SELECTOR, dest, asset.amount);
            }
            return abi.encodeWithSelector(TRANSFER_FROM_SELECTOR, source, dest, asset.amount);
        } else if (category == Category.ERC721) {
            if (isSafe) {
                return abi.encodeWithSelector(SAFE_TRANSFER_FROM_721_SELECTOR, source, dest, asset.id, "");
            }
            return abi.encodeWithSelector(TRANSFER_FROM_SELECTOR, source, dest, asset.id);
        } else if (category == Category.ERC1155) {
            uint256 amount = asset.amount != 0 ? asset.amount : 1;
            return abi.encodeWithSelector(SAFE_TRANSFER_FROM_1155_SELECTOR, source, dest, asset.id, amount, "");
        } else if (category == Category.CryptoKitties) {
            return abi.encodeWithSelector(TRANSFER_FROM_SELECTOR, source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function permit(Asset memory asset, address owner, address spender, bytes memory permitData) internal {
        require(asset.category == Category.ERC20, "MultiToken::Permit: Unsupported category");

        uint256 deadline;
        bytes32 r;
        bytes32 s;
        uint8 v;
        uint256 len = permitData.length;

        if (len == 97) {
            assembly {
                let p := add(permitData, 32)
                deadline := mload(p)
                r := mload(add(p, 32))
                s := mload(add(p, 64))
                v := byte(0, mload(add(p, 96)))
            }
        } else if (len == 96) {
            bytes32 vs;
            assembly {
                let p := add(permitData, 32)
                deadline := mload(p)
                r := mload(add(p, 32))
                vs := mload(add(p, 64))
            }
            s = bytes32(uint256(vs) & LOWER_255_MASK);
            v = uint8(uint256(vs) >> 255) + 27;
        } else {
            revert("MultiToken::Permit: Invalid permit length");
        }

        IERC20Permit(asset.assetAddress).permit(owner, spender, asset.amount, deadline, v, r, s);
    }

    function balanceOf(Asset memory asset, address target) internal view returns (uint256) {
        if (asset.category == Category.ERC20) {
            return IERC20(asset.assetAddress).balanceOf(target);
        } else if (asset.category == Category.ERC721) {
            return IERC721(asset.assetAddress).ownerOf(asset.id) == target ? 1 : 0;
        } else if (asset.category == Category.ERC1155) {
            return IERC1155(asset.assetAddress).balanceOf(target, asset.id);
        } else if (asset.category == Category.CryptoKitties) {
            return ICryptoKitties(asset.assetAddress).ownerOf(asset.id) == target ? 1 : 0;
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function approveAsset(Asset memory asset, address target) internal {
        if (asset.category == Category.ERC20) {
            IERC20(asset.assetAddress).approve(target, asset.amount);
        } else if (asset.category == Category.ERC721) {
            IERC721(asset.assetAddress).approve(target, asset.id);
        } else if (asset.category == Category.ERC1155) {
            IERC1155(asset.assetAddress).setApprovalForAll(target, true);
        } else if (asset.category == Category.CryptoKitties) {
            ICryptoKitties(asset.assetAddress).approve(target, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function isValid(Asset memory asset) internal pure returns (bool) {
        uint256 amount = asset.amount;
        if (amount == 0) {
            return false;
        }
        Category category = asset.category;
        if (category == Category.ERC20) {
            return asset.id == 0;
        }
        if (category == Category.ERC721 || category == Category.CryptoKitties) {
            return amount == 1;
        }
        return true;
    }

    function isSameAs(Asset memory asset, Asset memory otherAsset) internal pure returns (bool) {
        return
            asset.category == otherAsset.category &&
            asset.assetAddress == otherAsset.assetAddress &&
            asset.id == otherAsset.id;
    }
}
