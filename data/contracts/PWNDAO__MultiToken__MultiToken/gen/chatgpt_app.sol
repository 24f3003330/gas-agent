pragma solidity ^0.8.0;

import "openzeppelin-contracts/contracts/interfaces/IERC20.sol";
import "openzeppelin-contracts/contracts/interfaces/IERC721.sol";
import "openzeppelin-contracts/contracts/interfaces/IERC1155.sol";
import "openzeppelin-contracts/contracts/token/ERC20/extensions/draft-IERC20Permit.sol";
import "./interfaces/ICryptoKitties.sol";

library MultiToken {
    enum Category { ERC20, ERC721, ERC1155, CryptoKitties }

    struct Asset {
        Category category;
        address assetAddress;
        uint256 id;
        uint256 amount;
    }

    function transferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, false);
    }

    function safeTransferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, true);
    }

    function _transferAssetFrom(Asset memory asset, address source, address dest, bool isSafe) private {
        if (asset.category == Category.ERC20) {
            bool success = source == address(this)
                ? IERC20(asset.assetAddress).transfer(dest, asset.amount)
                : IERC20(asset.assetAddress).transferFrom(source, dest, asset.amount);
            require(success, isSafe ? "MultiToken: ERC20 transferFrom failed" : "MultiToken: ERC20 transfer failed");
        } else if (asset.category == Category.ERC721) {
            if (isSafe) {
                IERC721(asset.assetAddress).safeTransferFrom(source, dest, asset.id, "");
            } else {
                IERC721(asset.assetAddress).transferFrom(source, dest, asset.id);
            }
        } else if (asset.category == Category.ERC1155) {
            IERC1155(asset.assetAddress).safeTransferFrom(
                source, dest, asset.id, asset.amount == 0 ? 1 : asset.amount, ""
            );
        } else if (asset.category == Category.CryptoKitties) {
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
        if (asset.category == Category.ERC20) {
            return fromSender
                ? abi.encodeWithSelector(IERC20.transfer.selector, dest, asset.amount)
                : abi.encodeWithSelector(IERC20.transferFrom.selector, source, dest, asset.amount);
        } else if (asset.category == Category.ERC721) {
            return isSafe
                ? abi.encodeWithSelector(IERC721.safeTransferFrom.selector, source, dest, asset.id, "")
                : abi.encodeWithSelector(IERC721.transferFrom.selector, source, dest, asset.id);
        } else if (asset.category == Category.ERC1155) {
            return abi.encodeWithSelector(
                IERC1155.safeTransferFrom.selector,
                source,
                dest,
                asset.id,
                asset.amount == 0 ? 1 : asset.amount,
                ""
            );
        } else if (asset.category == Category.CryptoKitties) {
            return abi.encodeWithSelector(ICryptoKitties.transferFrom.selector, source, dest, asset.id);
        }
        revert("MultiToken: Unsupported category");
    }

    function permit(Asset memory asset, address owner, address spender, bytes memory permitData) internal {
        require(asset.category == Category.ERC20, "MultiToken::Permit: Unsupported category");
        require(permitData.length == 97 || permitData.length == 96, "MultiToken::Permit: Invalid permit length");

        uint256 deadline;
        bytes32 r;
        bytes32 s;
        uint8 v;

        assembly {
            deadline := mload(add(permitData, 32))
            r := mload(add(permitData, 64))
            let third := mload(add(permitData, 96))
            switch mload(permitData)
            case 97 {
                s := third
                v := byte(0, mload(add(permitData, 128)))
            }
            default {
                s := and(third, sub(shl(255, 1), 1))
                v := add(shr(255, third), 27)
            }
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
        }
        revert("MultiToken: Unsupported category");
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
        if (asset.amount == 0) return false;
        if (asset.category == Category.ERC20 && asset.id != 0) return false;
        if (
            (asset.category == Category.ERC721 || asset.category == Category.CryptoKitties)
                && asset.amount != 1
        ) return false;
        return true;
    }

    function isSameAs(Asset memory asset, Asset memory otherAsset) internal pure returns (bool) {
        return asset.category == otherAsset.category
            && asset.assetAddress == otherAsset.assetAddress
            && asset.id == otherAsset.id;
    }
}
