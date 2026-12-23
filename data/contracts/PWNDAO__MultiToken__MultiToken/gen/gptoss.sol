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

    /* --------------------------------------------------------------------- */
    /*                         Public (internal) Functions                    */
    /* --------------------------------------------------------------------- */

    function transferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, false);
    }

    function safeTransferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, true);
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

    function permit(
        Asset memory asset,
        address owner,
        address spender,
        bytes memory permitData
    ) internal {
        if (asset.category != Category.ERC20) {
            revert("MultiToken::Permit: Unsupported category");
        }

        IERC20Permit token = IERC20Permit(asset.assetAddress);
        uint256 deadline;
        bytes32 r;
        bytes32 s;
        uint8 v;

        if (permitData.length == 97) {
            // standard signature: deadline (32) | r (32) | s (32) | v (1)
            assembly {
                deadline := mload(add(permitData, 32))
                r := mload(add(permitData, 64))
                s := mload(add(permitData, 96))
                v := byte(0, mload(add(permitData, 128)))
            }
        } else if (permitData.length == 96) {
            // compact signature: deadline (32) | r (32) | vs (32)
            bytes32 vs;
            assembly {
                deadline := mload(add(permitData, 32))
                r := mload(add(permitData, 64))
                vs := mload(add(permitData, 96))
            }
            uint256 vsUint = uint256(vs);
            s = bytes32(vsUint & ((1 << 255) - 1));
            v = uint8((vsUint >> 255) + 27);
        } else {
            revert("MultiToken::Permit: Invalid permit length");
        }

        token.permit(owner, spender, asset.amount, deadline, v, r, s);
    }

    function balanceOf(Asset memory asset, address target) internal view returns (uint256) {
        if (asset.category == Category.ERC20) {
            return IERC20(asset.assetAddress).balanceOf(target);
        } else if (asset.category == Category.ERC721) {
            address owner = IERC721(asset.assetAddress).ownerOf(asset.id);
            return (owner == target) ? 1 : 0;
        } else if (asset.category == Category.ERC1155) {
            return IERC1155(asset.assetAddress).balanceOf(target, asset.id);
        } else if (asset.category == Category.CryptoKitties) {
            address owner = ICryptoKitties(asset.assetAddress).ownerOf(asset.id);
            return (owner == target) ? 1 : 0;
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
        if (asset.amount == 0) {
            return false;
        }

        if (asset.category == Category.ERC20) {
            if (asset.id != 0) {
                return false;
            }
        } else if (asset.category == Category.ERC721 || asset.category == Category.CryptoKitties) {
            if (asset.amount != 1) {
                return false;
            }
        }
        // ERC1155 has no extra constraints beyond amount > 0
        return true;
    }

    function isSameAs(Asset memory asset, Asset memory otherAsset) internal pure returns (bool) {
        return (asset.category == otherAsset.category &&
                asset.assetAddress == otherAsset.assetAddress &&
                asset.id == otherAsset.id);
    }

    /* --------------------------------------------------------------------- */
    /*                         Private Helper Functions                        */
    /* --------------------------------------------------------------------- */

    function _transferAssetFrom(
        Asset memory asset,
        address source,
        address dest,
        bool isSafe
    ) private {
        if (asset.category == Category.ERC20) {
            IERC20 token = IERC20(asset.assetAddress);
            bool success;
            if (source == address(this)) {
                success = token.transfer(dest, asset.amount);
            } else {
                success = token.transferFrom(source, dest, asset.amount);
            }
            if (isSafe) {
                require(success, "MultiToken: ERC20 transferFrom failed");
            } else {
                require(success, "MultiToken: ERC20 transfer failed");
            }
        } else if (asset.category == Category.ERC721) {
            IERC721 nft = IERC721(asset.assetAddress);
            if (isSafe) {
                nft.safeTransferFrom(source, dest, asset.id);
            } else {
                nft.transferFrom(source, dest, asset.id);
            }
        } else if (asset.category == Category.ERC1155) {
            IERC1155 token1155 = IERC1155(asset.assetAddress);
            uint256 amount = asset.amount != 0 ? asset.amount : 1;
            token1155.safeTransferFrom(source, dest, asset.id, amount, "");
        } else if (asset.category == Category.CryptoKitties) {
            ICryptoKitties ck = ICryptoKitties(asset.assetAddress);
            ck.transferFrom(source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    function _transferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender,
        bool isSafe
    ) private pure returns (bytes memory) {
        if (asset.category == Category.ERC20) {
            if (fromSender) {
                return abi.encodeWithSelector(IERC20.transfer.selector, dest, asset.amount);
            } else {
                return abi.encodeWithSelector(IERC20.transferFrom.selector, source, dest, asset.amount);
            }
        } else if (asset.category == Category.ERC721) {
            if (isSafe) {
                return abi.encodeWithSelector(IERC721.safeTransferFrom.selector, source, dest, asset.id);
            } else {
                return abi.encodeWithSelector(IERC721.transferFrom.selector, source, dest, asset.id);
            }
        } else if (asset.category == Category.ERC1155) {
            uint256 amount = asset.amount != 0 ? asset.amount : 1;
            return abi.encodeWithSelector(
                IERC1155.safeTransferFrom.selector,
                source,
                dest,
                asset.id,
                amount,
                ""
            );
        } else if (asset.category == Category.CryptoKitties) {
            return abi.encodeWithSelector(ICryptoKitties.transferFrom.selector, source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }
}
