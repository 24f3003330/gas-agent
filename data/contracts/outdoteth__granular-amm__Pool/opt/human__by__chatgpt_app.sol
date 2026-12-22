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

    struct LpAdd {
        SubpoolToken[] tokens;
        uint256 subpoolId;
        uint256 ethAmount;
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
    address public token;
    mapping(uint256 => Subpool) public _subpools;

    constructor(address _token, bytes32[] memory _merkleRoots) {
        token = _token;
        subpoolCount = _merkleRoots.length;

        for (uint256 i; i < _merkleRoots.length; ++i) {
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

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalRequiredEthInput;

        for (uint256 i; i < lpAdds.length; ++i) {
            LpAdd memory lpAdd = lpAdds[i];
            Subpool storage subpool = _subpools[lpAdd.subpoolId];
            uint256 tokenCount = lpAdd.tokens.length;

            uint256 requiredEthInput = subpool.nftReserves != 0
                ? (subpool.ethReserves * tokenCount) / subpool.nftReserves
                : lpAdd.ethAmount;
            totalRequiredEthInput += requiredEthInput;

            uint256 shares = subpool.nftReserves != 0
                ? (subpool.lpToken.totalSupply() * tokenCount) / subpool.nftReserves
                : lpAdd.ethAmount * tokenCount;
            subpool.lpToken.mint(msg.sender, shares);

            subpool.ethReserves += requiredEthInput;
            subpool.nftReserves += tokenCount;
            subpool.init = true;

            for (uint256 j; j < tokenCount; ++j) {
                require(validateSubpoolToken(lpAdd.tokens[j], subpool.merkleRoot), "Invalid tokenId");
                ERC721(token).transferFrom(msg.sender, address(this), lpAdd.tokens[j].tokenId);
            }
        }

        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalRequiredEthInput;
        uint256 totalEthOutput;

        for (uint256 i; i < swaps.length; ++i) {
            Swap memory _swap = swaps[i];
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

            for (uint256 j; j < tokenCount; ++j) {
                require(validateSubpoolToken(_swap.tokens[j], subpool.merkleRoot), "Invalid tokenId");
                if (_swap.isBuy) {
                    ERC721(token).transferFrom(address(this), msg.sender, _swap.tokens[j].tokenId);
                } else {
                    ERC721(token).transferFrom(msg.sender, address(this), _swap.tokens[j].tokenId);
                }
            }
        }

        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");
        payable(msg.sender).transfer(totalEthOutput);
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEthOutput;

        for (uint256 i; i < lpRemoves.length; ++i) {
            LpRemove memory lpRemove = lpRemoves[i];
            Subpool storage subpool = _subpools[lpRemove.subpoolId];
            uint256 tokenCount = lpRemove.tokens.length;

            uint256 ethOutput = (subpool.ethReserves * tokenCount) / subpool.nftReserves;
            totalEthOutput += ethOutput;

            uint256 shares = (subpool.lpToken.totalSupply() * tokenCount) / subpool.nftReserves;
            subpool.lpToken.burn(msg.sender, shares);

            subpool.ethReserves -= ethOutput;
            subpool.nftReserves -= tokenCount;

            for (uint256 j; j < tokenCount; ++j) {
                require(validateSubpoolToken(lpRemove.tokens[j], subpool.merkleRoot), "Invalid tokenId");
                ERC721(token).transferFrom(address(this), msg.sender, lpRemove.tokens[j].tokenId);
            }
        }

        payable(msg.sender).transfer(totalEthOutput);
    }

    function price(uint256 subpoolId) public view returns (uint256) {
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

    function validateSubpoolToken(SubpoolToken memory _token, bytes32 _merkleRoot) public pure returns (bool) {
        return MerkleProof.verify(_token.proof, _merkleRoot, keccak256(abi.encodePacked(_token.tokenId)));
    }
}
