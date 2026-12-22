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
            _subpools[i] = Subpool({
                merkleRoot: _merkleRoots[i],
                nftReserves: 0,
                ethReserves: 0,
                lpToken: new ERC20MintBurn(),
                init: false
            });
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalEth;
        ERC721 nft = ERC721(token);

        for (uint256 i; i < lpAdds.length; ++i) {
            LpAdd memory item = lpAdds[i];
            Subpool storage pool = _subpools[item.subpoolId];
            uint256 count = item.tokens.length;

            for (uint256 j; j < count; ++j) {
                require(
                    validateSubpoolToken(item.tokens[j], pool.merkleRoot),
                    "Invalid tokenId"
                );
            }

            uint256 ethAmount;
            uint256 lpAmount;
            if (pool.nftReserves == 0) {
                ethAmount = item.ethAmount;
                lpAmount = ethAmount;
            } else {
                ethAmount = (pool.ethReserves * count) / pool.nftReserves;
                lpAmount = (pool.lpToken.totalSupply() * count) / pool.nftReserves;
            }

            totalEth += ethAmount;
            pool.ethReserves += ethAmount;
            pool.nftReserves += count;
            pool.init = true;
            pool.lpToken.mint(msg.sender, lpAmount);

            for (uint256 j; j < count; ++j) {
                nft.transferFrom(msg.sender, address(this), item.tokens[j].tokenId);
            }
        }

        require(msg.value == totalEth, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalEthInput;
        uint256 totalEthOutput;
        ERC721 nft = ERC721(token);

        for (uint256 i; i < swaps.length; ++i) {
            Swap memory item = swaps[i];
            Subpool storage pool = _subpools[item.subpoolId];
            uint256 count = item.tokens.length;

            for (uint256 j; j < count; ++j) {
                require(
                    validateSubpoolToken(item.tokens[j], pool.merkleRoot),
                    "Invalid tokenId"
                );
            }

            if (item.isBuy) {
                uint256 input = (count * pool.ethReserves) / (pool.nftReserves - count);
                totalEthInput += input;
                pool.ethReserves += input;
                pool.nftReserves -= count;

                for (uint256 j; j < count; ++j) {
                    nft.transferFrom(address(this), msg.sender, item.tokens[j].tokenId);
                }
            } else {
                uint256 output = (count * pool.ethReserves) / (pool.nftReserves + count);
                totalEthOutput += output;
                pool.ethReserves -= output;
                pool.nftReserves += count;

                for (uint256 j; j < count; ++j) {
                    nft.transferFrom(msg.sender, address(this), item.tokens[j].tokenId);
                }
            }
        }

        require(msg.value == totalEthInput, "Incorrect eth amount");
        if (totalEthOutput != 0) {
            (bool success, ) = payable(msg.sender).call{value: totalEthOutput}("");
            require(success);
        }
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEthOutput;
        ERC721 nft = ERC721(token);

        for (uint256 i; i < lpRemoves.length; ++i) {
            LpRemove memory item = lpRemoves[i];
            Subpool storage pool = _subpools[item.subpoolId];
            uint256 count = item.tokens.length;

            for (uint256 j; j < count; ++j) {
                require(
                    validateSubpoolToken(item.tokens[j], pool.merkleRoot),
                    "Invalid tokenId"
                );
            }

            uint256 output = (pool.ethReserves * count) / pool.nftReserves;
            uint256 lpAmount = (pool.lpToken.totalSupply() * count) / pool.nftReserves;

            pool.ethReserves -= output;
            pool.nftReserves -= count;
            pool.lpToken.burn(msg.sender, lpAmount);
            totalEthOutput += output;

            for (uint256 j; j < count; ++j) {
                nft.transferFrom(address(this), msg.sender, item.tokens[j].tokenId);
            }
        }

        if (totalEthOutput != 0) {
            (bool success, ) = payable(msg.sender).call{value: totalEthOutput}("");
            require(success);
        }
    }

    function price(uint256 subpoolId) public view returns (uint256) {
        Subpool storage pool = _subpools[subpoolId];
        return pool.ethReserves / pool.nftReserves;
    }

    function getBuyInput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage pool = _subpools[subpoolId];
        return (amount * pool.ethReserves) / (pool.nftReserves - amount);
    }

    function getSellOutput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage pool = _subpools[subpoolId];
        return (amount * pool.ethReserves) / (pool.nftReserves + amount);
    }

    function validateSubpoolToken(
        SubpoolToken memory _token,
        bytes32 _merkleRoot
    ) public pure returns (bool) {
        bytes32 leaf = keccak256(abi.encodePacked(_token.tokenId));
        return MerkleProof.verify(_token.proof, _merkleRoot, leaf);
    }
}
