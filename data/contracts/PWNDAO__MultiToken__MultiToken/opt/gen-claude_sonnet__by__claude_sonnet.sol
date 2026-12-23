// SPDX-License-Identifier: GPL-3.0-only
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
        Category category = asset.category;
        address token = asset.assetAddress;
        if (category == Category.ERC20) {
            bool success = source == address(this)
                ? IERC20(token).transfer(dest, asset.amount)
                : IERC20(token).transferFrom(source, dest, asset.amount);
            require(
                success,
                isSafe ? "MultiToken: ERC20 transferFrom failed" : "MultiToken: ERC20 transfer failed"
            );
        } else if (category == Category.ERC721) {
            if (!isSafe) {
                IERC721(token).transferFrom(source, dest, asset.id);
            } else {
                IERC721(token).safeTransferFrom(source, dest, asset.id, "");
            }
        } else if (category == Category.ERC1155) {
            uint256 amount = asset.amount;
            IERC1155(token).safeTransferFrom(
                source, dest, asset.id, amount == 0 ? 1 : amount, ""
            );
        } else if (category == Category.CryptoKitties) {
            ICryptoKitties(token).transferFrom(source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function transferAssetFromCalldata(Asset memory asset, address source, address dest, bool fromSender)
        pure internal returns (bytes memory)
    {
        return _transferAssetFromCalldata(asset, source, dest, fromSender, false);
    }

    function safeTransferAssetFromCalldata(Asset memory asset, address source, address dest, bool fromSender)
        pure internal returns (bytes memory)
    {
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
                return abi.encodeWithSignature("transfer(address,uint256)", dest, asset.amount);
            }
            return abi.encodeWithSignature(
                "transferFrom(address,address,uint256)", source, dest, asset.amount
            );
        } else if (category == Category.ERC721) {
            if (!isSafe) {
                return abi.encodeWithSignature(
                    "transferFrom(address,address,uint256)", source, dest, asset.id
                );
            }
            return abi.encodeWithSignature(
                "safeTransferFrom(address,address,uint256,bytes)", source, dest, asset.id, bytes("")
            );
        } else if (category == Category.ERC1155) {
            uint256 amount = asset.amount;
            return abi.encodeWithSignature(
                "safeTransferFrom(address,address,uint256,uint256,bytes)",
                source, dest, asset.id, amount == 0 ? 1 : amount, bytes("")
            );
        } else if (category == Category.CryptoKitties) {
            return abi.encodeWithSignature(
                "transferFrom(address,address,uint256)", source, dest, asset.id
            );
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function permit(Asset memory asset, address owner, address spender, bytes memory permitData) internal {
        if (asset.category != Category.ERC20) {
            revert("MultiToken::Permit: Unsupported category");
        }

        uint256 deadline;
        bytes32 r;
        bytes32 s;
        uint8 v;

        uint256 len = permitData.length;
        if (len == 97) {
            assembly {
                deadline := mload(add(permitData, 32))
                r := mload(add(permitData, 64))
                s := mload(add(permitData, 96))
                v := byte(0, mload(add(permitData, 128)))
            }
        } else if (len == 96) {
            bytes32 vs;
            assembly {
                deadline := mload(add(permitData, 32))
                r := mload(add(permitData, 64))
                vs := mload(add(permitData, 96))
            }
            s = vs & bytes32(0x7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff);
            v = uint8(uint256(vs) >> 255) + 27;
        } else {
            revert("MultiToken::Permit: Invalid permit length");
        }

        IERC20Permit(asset.assetAddress).permit(owner, spender, asset.amount, deadline, v, r, s);
    }

    function balanceOf(Asset memory asset, address target) internal view returns (uint256) {
        Category category = asset.category;
        if (category == Category.ERC20) {
            return IERC20(asset.assetAddress).balanceOf(target);
        } else if (category == Category.ERC721) {
            return IERC721(asset.assetAddress).ownerOf(asset.id) == target ? 1 : 0;
        } else if (category == Category.ERC1155) {
            return IERC1155(asset.assetAddress).balanceOf(target, asset.id);
        } else if (category == Category.CryptoKitties) {
            return ICryptoKitties(asset.assetAddress).ownerOf(asset.id) == target ? 1 : 0;
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function approveAsset(Asset memory asset, address target) internal {
        Category category = asset.category;
        if (category == Category.ERC20) {
            IERC20(asset.assetAddress).approve(target, asset.amount);
        } else if (category == Category.ERC721) {
            IERC721(asset.assetAddress).approve(target, asset.id);
        } else if (category == Category.ERC1155) {
            IERC1155(asset.assetAddress).setApprovalForAll(target, true);
        } else if (category == Category.CryptoKitties) {
            ICryptoKitties(asset.assetAddress).approve(target, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function isValid(Asset memory asset) internal pure returns (bool) {
        Category category = asset.category;
        uint256 amount = asset.amount;
        if (category == Category.ERC20 && asset.id != 0) {
            return false;
        }
        if (
            (category == Category.ERC721 || category == Category.CryptoKitties)
                && amount != 1
        ) {
            return false;
        }
        return amount != 0;
    }

    function isSameAs(Asset memory asset, Asset memory otherAsset) internal pure returns (bool) {
        return
            asset.category == otherAsset.category &&
            asset.assetAddress == otherAsset.assetAddress &&
            asset.id == otherAsset.id;
    }
}
