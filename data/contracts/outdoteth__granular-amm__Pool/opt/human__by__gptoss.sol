// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {MerkleProof} from "openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol";
import {ERC721} from "solmate/tokens/ERC721.sol";

import {ERC20MintBurn} from "./ERC20MintBurn.sol";

contract Pool {
    struct Subpool {
        bytes32 merkleRoot;
        uint256 nftReserves;
        uint256 ethReserves;
        ERC20MintBurn lpToken;
        bool init;
    }

    struct SubpoolToken {
        uint256 tokenId;
        bytes32[] proof;
    }

    // === FUNCTION INPUTS ===

    struct LpAdd {
        SubpoolToken[] tokens;
        uint256 subpoolId;
        uint256 ethAmount; // only used on first-lp/init. can be ignored otherwise.
    }

    struct Swap {
        SubpoolToken[] tokens;
        uint256 subpoolId;
        bool isBuy;
    }

    struct LpRemove {
        SubpoolToken[] tokens;
        uint256 subpoolId;
    }

    uint256 public subpoolCount;
    address public immutable token;
    mapping(uint256 => Subpool) public _subpools;

    constructor(address _token, bytes32[] memory _merkleRoots) {
        token = _token;
        subpoolCount = _merkleRoots.length;

        unchecked {
            for (uint256 i = 0; i < _merkleRoots.length; ++i) {
                ERC20MintBurn lpToken = new ERC20MintBurn("lp token", "LPT");
                _subpools[i] = Subpool({
                    merkleRoot: _merkleRoots[i],
                    ethReserves: 0,
                    nftReserves: 0,
                    lpToken: lpToken,
                    init: false
                });
            }
        }
    }

    function subpools(uint256 id) external view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] calldata lpAdds) external payable {
        uint256 totalRequiredEthInput = 0;
        address nftAddr = token;
        ERC721 nft = ERC721(nftAddr);

        unchecked {
            for (uint256 i = 0; i < lpAdds.length; ++i) {
                LpAdd calldata lpAdd = lpAdds[i];
                Subpool storage subpool = _subpools[lpAdd.subpoolId];
                uint256 tokenCount = lpAdd.tokens.length;

                // calculate required eth input
                uint256 requiredEthInput = subpool.nftReserves != 0
                    ? (subpool.ethReserves * tokenCount) / subpool.nftReserves
                    : lpAdd.ethAmount;
                totalRequiredEthInput += requiredEthInput;

                // mint lp tokens
                uint256 shares = subpool.nftReserves != 0
                    ? (subpool.lpToken.totalSupply() * tokenCount) / subpool.nftReserves
                    : lpAdd.ethAmount * tokenCount;
                subpool.lpToken.mint(msg.sender, shares);

                // update reserves
                subpool.ethReserves += requiredEthInput;
                subpool.nftReserves += tokenCount;
                subpool.init = true;

                for (uint256 j = 0; j < tokenCount; ++j) {
                    require(validateSubpoolToken(lpAdd.tokens[j], subpool.merkleRoot), "Invalid tokenId");
                    nft.transferFrom(msg.sender, address(this), lpAdd.tokens[j].tokenId);
                }
            }
        }

        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");
    }

    function swap(Swap[] calldata swaps) external payable {
        uint256 totalRequiredEthInput = 0;
        uint256 totalEthOutput = 0;
        address nftAddr = token;
        ERC721 nft = ERC721(nftAddr);

        unchecked {
            for (uint256 i = 0; i < swaps.length; ++i) {
                Swap calldata _swap = swaps[i];
                Subpool storage subpool = _subpools[_swap.subpoolId];
                uint256 tokenCount = _swap.tokens.length;

                if (_swap.isBuy) {
                    uint256 requiredEthInput = getBuyInput(_swap.subpoolId, tokenCount);
                    totalRequiredEthInput += requiredEthInput;

                    subpool.nftReserves -= tokenCount;
                    subpool.ethReserves += requiredEthInput;
                } else {
                    uint256 ethOutput = getSellOutput(_swap.subpoolId, tokenCount);
                    totalEthOutput += ethOutput;

                    subpool.nftReserves += tokenCount;
                    subpool.ethReserves -= ethOutput;
                }

                for (uint256 j = 0; j < tokenCount; ++j) {
                    require(validateSubpoolToken(_swap.tokens[j], subpool.merkleRoot), "Invalid tokenId");
                    if (_swap.isBuy) {
                        nft.transferFrom(address(this), msg.sender, _swap.tokens[j].tokenId);
                    } else {
                        nft.transferFrom(msg.sender, address(this), _swap.tokens[j].tokenId);
                    }
                }
            }
        }

        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");
        payable(msg.sender).transfer(totalEthOutput);
    }

    function remove(LpRemove[] calldata lpRemoves) external {
        uint256 totalEthOutput = 0;
        address nftAddr = token;
        ERC721 nft = ERC721(nftAddr);

        unchecked {
            for (uint256 i = 0; i < lpRemoves.length; ++i) {
                LpRemove calldata lpRemove = lpRemoves[i];
                Subpool storage subpool = _subpools[lpRemove.subpoolId];
                uint256 tokenCount = lpRemove.tokens.length;

                uint256 ethOutput = (subpool.ethReserves * tokenCount) / subpool.nftReserves;
                totalEthOutput += ethOutput;

                uint256 shares = (subpool.lpToken.totalSupply() * tokenCount) / subpool.nftReserves;
                subpool.lpToken.burn(msg.sender, shares);

                subpool.ethReserves -= ethOutput;
                subpool.nftReserves -= tokenCount;

                for (uint256 j = 0; j < tokenCount; ++j) {
                    require(validateSubpoolToken(lpRemove.tokens[j], subpool.merkleRoot), "Invalid tokenId");
                    nft.transferFrom(address(this), msg.sender, lpRemove.tokens[j].tokenId);
                }
            }
        }

        payable(msg.sender).transfer(totalEthOutput);
    }

    function price(uint256 subpoolId) external view returns (uint256) {
        Subpool storage subpool = _subpools[subpoolId];
        return subpool.ethReserves / subpool.nftReserves;
    }

    function getBuyInput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage subpool = _subpools[subpoolId];
        return (amount * subpool.ethReserves) / (subpool.nftReserves - amount);
    }

    function getSellOutput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage subpool = _subpools[subpoolId];
        return (amount * subpool.ethReserves) / (subpool.nftReserves + amount);
    }

    // todo: this can be in a seperate contract that an admin can change
    function validateSubpoolToken(SubpoolToken memory _token, bytes32 _merkleRoot) public pure returns (bool) {
        return MerkleProof.verify(_token.proof, _merkleRoot, keccak256(abi.encodePacked(_token.tokenId)));
    }
}
