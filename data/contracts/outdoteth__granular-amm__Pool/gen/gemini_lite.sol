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
        for (uint256 i = 0; i < _merkleRoots.length; i++) {
            ERC20MintBurn lpToken = new ERC20MintBurn("LP Token", "LP", 18);
            _subpools[i] = Subpool({
                merkleRoot: _merkleRoots[i],
                nftReserves: 0,
                ethReserves: 0,
                lpToken: lpToken,
                init: false
            });
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function validateSubpoolToken(SubpoolToken memory _token, bytes32 _merkleRoot) public pure returns (bool) {
        bytes32 leaf = keccak256(abi.encodePacked(_token.tokenId));
        return MerkleProof.verify(_token.proof, _merkleRoot, leaf);
    }

    function price(uint256 subpoolId) public view returns (uint256) {
        Subpool memory pool = _subpools[subpoolId];
        if (pool.nftReserves == 0) return 0;
        return pool.ethReserves / pool.nftReserves;
    }

    function getBuyInput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool memory pool = _subpools[subpoolId];
        return (amount * pool.ethReserves) / (pool.nftReserves - amount);
    }

    function getSellOutput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool memory pool = _subpools[subpoolId];
        return (amount * pool.ethReserves) / (pool.nftReserves + amount);
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalEthRequired = 0;
        uint256[] memory ethAmounts = new uint256[](lpAdds.length);

        for (uint256 i = 0; i < lpAdds.length; i++) {
            LpAdd memory lpAdd = lpAdds[i];
            Subpool storage pool = _subpools[lpAdd.subpoolId];
            uint256 numTokens = lpAdd.tokens.length;
            require(numTokens > 0, "No tokens provided");

            for (uint256 j = 0; j < numTokens; j++) {
                require(validateSubpoolToken(lpAdd.tokens[j], pool.merkleRoot), "Invalid tokenId");
            }

            uint256 ethRequired;
            uint256 lpMintAmount;

            if (!pool.init) {
                ethRequired = lpAdd.ethAmount;
                lpMintAmount = ethRequired; // Or based on initial deposit
            } else {
                ethRequired = (pool.ethReserves * numTokens) / pool.nftReserves;
                uint256 totalSupply = pool.lpToken.totalSupply();
                lpMintAmount = (totalSupply * numTokens) / pool.nftReserves;
            }

            ethAmounts[i] = ethRequired;
            totalEthRequired += ethRequired;

            pool.ethReserves += ethRequired;
            pool.nftReserves += numTokens;
            pool.init = true;

            for (uint256 j = 0; j < numTokens; j++) {
                ERC721(token).transferFrom(msg.sender, address(this), lpAdd.tokens[j].tokenId);
            }

            pool.lpToken.mint(msg.sender, lpMintAmount);
        }

        require(msg.value == totalEthRequired, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalEthRequired = 0;
        uint256 totalEthOutput = 0;

        for (uint256 i = 0; i < swaps.length; i++) {
            Swap memory sw = swaps[i];
            Subpool storage pool = _subpools[sw.subpoolId];
            uint256 numTokens = sw.tokens.length;
            require(numTokens > 0, "No tokens provided");

            for (uint256 j = 0; j < numTokens; j++) {
                require(validateSubpoolToken(sw.tokens[j], pool.merkleRoot), "Invalid tokenId");
            }

            if (sw.isBuy) {
                uint256 ethRequired = getBuyInput(sw.subpoolId, numTokens);
                totalEthRequired += ethRequired;

                pool.ethReserves += ethRequired;
                pool.nftReserves -= numTokens;

                for (uint256 j = 0; j < numTokens; j++) {
                    ERC721(token).transferFrom(address(this), msg.sender, sw.tokens[j].tokenId);
                }
            } else {
                uint256 ethOutput = getSellOutput(sw.subpoolId, numTokens);
                totalEthOutput += ethOutput;

                pool.ethReserves -= ethOutput;
                pool.nftReserves += numTokens;

                for (uint256 j = 0; j < numTokens; j++) {
                    ERC721(token).transferFrom(msg.sender, address(this), sw.tokens[j].tokenId);
                }
            }
        }

        require(msg.value == totalEthRequired, "Incorrect eth amount");

        if (totalEthOutput > 0) {
            (bool success, ) = payable(msg.sender).call{value: totalEthOutput}("");
            require(success, "ETH transfer failed");
        }
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEthOutput = 0;

        for (uint256 i = 0; i < lpRemoves.length; i++) {
            LpRemove memory rem = lpRemoves[i];
            Subpool storage pool = _subpools[rem.subpoolId];
            uint256 numTokens = rem.tokens.length;
            require(numTokens > 0, "No tokens provided");

            for (uint256 j = 0; j < numTokens; j++) {
                require(validateSubpoolToken(rem.tokens[j], pool.merkleRoot), "Invalid tokenId");
            }

            uint256 ethOutput = (pool.ethReserves * numTokens) / pool.nftReserves;
            uint256 totalSupply = pool.lpToken.totalSupply();
            uint256 lpBurnAmount = (totalSupply * numTokens) / pool.nftReserves;

            totalEthOutput += ethOutput;

            pool.ethReserves -= ethOutput;
            pool.nftReserves -= numTokens;

            pool.lpToken.burn(msg.sender, lpBurnAmount);

            for (uint256 j = 0; j < numTokens; j++) {
                ERC721(token).transferFrom(address(this), msg.sender, rem.tokens[j].tokenId);
            }
        }

        if (totalEthOutput > 0) {
            (bool success, ) = payable(msg.sender).call{value: totalEthOutput}("");
            require(success, "ETH transfer failed");
        }
    }
}
