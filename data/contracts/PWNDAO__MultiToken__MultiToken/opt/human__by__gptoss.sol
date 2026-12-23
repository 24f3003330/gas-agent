// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

import "openzeppelin-contracts/contracts/interfaces/IERC20.sol";
import "openzeppelin-contracts/contracts/interfaces/IERC721.sol";
import "openzeppelin-contracts/contracts/interfaces/IERC1155.sol";
import "openzeppelin-contracts/contracts/token/ERC20/extensions/draft-IERC20Permit.sol";

import "./interfaces/ICryptoKitties.sol";

library MultiToken {
    /*//////////////////////////////////////////////////////////////
                                 ENUMS
    //////////////////////////////////////////////////////////////*/

    enum Category {
        ERC20,
        ERC721,
        ERC1155,
        CryptoKitties
    }

    /*//////////////////////////////////////////////////////////////
                                 STRUCTS
    //////////////////////////////////////////////////////////////*/

    struct Asset {
        Category category;
        address assetAddress;
        uint256 id;
        uint256 amount;
    }

    /*//////////////////////////////////////////////////////////////
                           SELECTOR CONSTANTS
    //////////////////////////////////////////////////////////////*/

    bytes4 private constant ERC20_TRANSFER_SELECTOR = IERC20.transfer.selector;
    bytes4 private constant ERC20_TRANSFERFROM_SELECTOR = IERC20.transferFrom.selector;
    bytes4 private constant ERC721_TRANSFERFROM_SELECTOR = IERC721.transferFrom.selector;
    bytes4 private constant ERC721_SAFETRANSFERFROM_SELECTOR = IERC721.safeTransferFrom.selector;
    bytes4 private constant ERC1155_SAFETRANSFERFROM_SELECTOR = IERC1155.safeTransferFrom.selector;
    bytes4 private constant CK_TRANSFERFROM_SELECTOR = ICryptoKitties.transferFrom.selector;

    /*----------------------------------------------------------*|
    |*  # TRANSFER ASSET                                        *|
    |*----------------------------------------------------------*/

    function transferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, false);
    }

    function safeTransferAssetFrom(Asset memory asset, address source, address dest) internal {
        _transferAssetFrom(asset, source, dest, true);
    }

    function _transferAssetFrom(Asset memory asset, address source, address dest, bool isSafe) private {
        Category cat = asset.category;

        if (cat == Category.ERC20) {
            if (source == address(this)) {
                require(IERC20(asset.assetAddress).transfer(dest, asset.amount), "MultiToken: ERC20 transfer failed");
            } else {
                require(IERC20(asset.assetAddress).transferFrom(source, dest, asset.amount), "MultiToken: ERC20 transferFrom failed");
            }
        } else if (cat == Category.ERC721) {
            if (!isSafe) {
                IERC721(asset.assetAddress).transferFrom(source, dest, asset.id);
            } else {
                IERC721(asset.assetAddress).safeTransferFrom(source, dest, asset.id, "");
            }
        } else if (cat == Category.ERC1155) {
            uint256 amt = asset.amount == 0 ? 1 : asset.amount;
            IERC1155(asset.assetAddress).safeTransferFrom(source, dest, asset.id, amt, "");
        } else if (cat == Category.CryptoKitties) {
            ICryptoKitties(asset.assetAddress).transferFrom(source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    /*----------------------------------------------------------*|
    |*  # TRANSFER ASSET CALLDATA                               *|
    |*----------------------------------------------------------*/

    function transferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender
    ) pure internal returns (bytes memory) {
        return _transferAssetFromCalldata(asset, source, dest, fromSender, false);
    }

    function safeTransferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender
    ) pure internal returns (bytes memory) {
        return _transferAssetFromCalldata(asset, source, dest, fromSender, true);
    }

    function _transferAssetFromCalldata(
        Asset memory asset,
        address source,
        address dest,
        bool fromSender,
        bool isSafe
    ) pure private returns (bytes memory) {
        Category cat = asset.category;

        if (cat == Category.ERC20) {
            if (fromSender) {
                return abi.encodeWithSelector(ERC20_TRANSFER_SELECTOR, dest, asset.amount);
            } else {
                return abi.encodeWithSelector(ERC20_TRANSFERFROM_SELECTOR, source, dest, asset.amount);
            }
        } else if (cat == Category.ERC721) {
            if (!isSafe) {
                return abi.encodeWithSelector(ERC721_TRANSFERFROM_SELECTOR, source, dest, asset.id);
            } else {
                return abi.encodeWithSelector(ERC721_SAFETRANSFERFROM_SELECTOR, source, dest, asset.id, "");
            }
        } else if (cat == Category.ERC1155) {
            uint256 amt = asset.amount == 0 ? 1 : asset.amount;
            return abi.encodeWithSelector(ERC1155_SAFETRANSFERFROM_SELECTOR, source, dest, asset.id, amt, "");
        } else if (cat == Category.CryptoKitties) {
            return abi.encodeWithSelector(CK_TRANSFERFROM_SELECTOR, source, dest, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    /*----------------------------------------------------------*|
    |*  # PERMIT                                                *|
    |*----------------------------------------------------------*/

    function permit(
        Asset memory asset,
        address owner,
        address spender,
        bytes memory permitData
    ) internal {
        if (asset.category != Category.ERC20) {
            revert("MultiToken::Permit: Unsupported category");
        }

        uint256 deadline;
        bytes32 r;
        bytes32 s;
        uint8 v;

        if (permitData.length == 97) {
            assembly {
                deadline := mload(add(permitData, 0x20))
                r := mload(add(permitData, 0x40))
                s := mload(add(permitData, 0x60))
                v := byte(0, mload(add(permitData, 0x80)))
            }
        } else if (permitData.length == 96) {
            bytes32 vs;
            assembly {
                deadline := mload(add(permitData, 0x20))
                r := mload(add(permitData, 0x40))
                vs := mload(add(permitData, 0x60))
            }
            s = vs & bytes32(0x7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff);
            v = uint8((uint256(vs) >> 255) + 27);
        } else {
            revert("MultiToken::Permit: Invalid permit length");
        }

        IERC20Permit(asset.assetAddress).permit(owner, spender, asset.amount, deadline, v, r, s);
    }

    /*----------------------------------------------------------*|
    |*  # BALANCE OF                                            *|
    |*----------------------------------------------------------*/

    function balanceOf(Asset memory asset, address target) internal view returns (uint256) {
        Category cat = asset.category;

        if (cat == Category.ERC20) {
            return IERC20(asset.assetAddress).balanceOf(target);
        } else if (cat == Category.ERC721) {
            return IERC721(asset.assetAddress).ownerOf(asset.id) == target ? 1 : 0;
        } else if (cat == Category.ERC1155) {
            return IERC1155(asset.assetAddress).balanceOf(target, asset.id);
        } else if (cat == Category.CryptoKitties) {
            return ICryptoKitties(asset.assetAddress).ownerOf(asset.id) == target ? 1 : 0;
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    /*----------------------------------------------------------*|
    |*  # APPROVE ASSET                                         *|
    |*----------------------------------------------------------*/

    function approveAsset(Asset memory asset, address target) internal {
        Category cat = asset.category;

        if (cat == Category.ERC20) {
            IERC20(asset.assetAddress).approve(target, asset.amount);
        } else if (cat == Category.ERC721) {
            IERC721(asset.assetAddress).approve(target, asset.id);
        } else if (cat == Category.ERC1155) {
            IERC1155(asset.assetAddress).setApprovalForAll(target, true);
        } else if (cat == Category.CryptoKitties) {
            ICryptoKitties(asset.assetAddress).approve(target, asset.id);
        } else {
            revert("MultiToken: Unsupported category");
        }
    }

    /*----------------------------------------------------------*|
    |*  # ASSET CHECKS                                          *|
    |*----------------------------------------------------------*/

    function isValid(Asset memory asset) internal pure returns (bool) {
        if (asset.amount == 0) return false;

        if (asset.category == Category.ERC20) {
            if (asset.id != 0) return false;
        } else if (asset.category == Category.ERC721 || asset.category == Category.CryptoKitties) {
            if (asset.amount != 1) return false;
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
