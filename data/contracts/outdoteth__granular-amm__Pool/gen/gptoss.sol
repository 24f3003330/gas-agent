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
            // Create a distinct LP token for each subpool.
            // The ERC20MintBurn contract is assumed to have a constructor
            // (string memory name, string memory symbol).
            string memory name = string(abi.encodePacked("LP Token ", _toString(i)));
            string memory symbol = string(abi.encodePacked("LP", _toString(i)));
            ERC20MintBurn lp = new ERC20MintBurn(name, symbol);
            _subpools[i] = Subpool({
                merkleRoot: _merkleRoots[i],
                nftReserves: 0,
                ethReserves: 0,
                lpToken: lp,
                init: false
            });
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalEthRequired = 0;
        for (uint256 i = 0; i < lpAdds.length; i++) {
            LpAdd memory entry = lpAdds[i];
            Subpool storage sp = _subpools[entry.subpoolId];
            uint256 numTokens = entry.tokens.length;

            // Verify each token
            for (uint256 j = 0; j < entry.tokens.length; j++) {
                require(
                    validateSubpoolToken(entry.tokens[j], sp.merkleRoot),
                    "Invalid tokenId"
                );
                // Transfer NFT from sender to pool
                ERC721(token).transferFrom(
                    msg.sender,
                    address(this),
                    entry.tokens[j].tokenId
                );
            }

            uint256 ethRequired;
            if (sp.nftReserves == 0) {
                ethRequired = entry.ethAmount;
            } else {
                ethRequired = (sp.ethReserves * numTokens) / sp.nftReserves;
            }

            totalEthRequired += ethRequired;

            // Mint LP tokens
            uint256 lpMint;
            if (sp.nftReserves == 0) {
                // First liquidity provider gets LP tokens equal to ETH deposited
                lpMint = ethRequired;
            } else {
                uint256 totalSupply = sp.lpToken.totalSupply();
                lpMint = (totalSupply * numTokens) / sp.nftReserves;
            }
            sp.lpToken.mint(msg.sender, lpMint);

            // Update reserves
            sp.ethReserves += ethRequired;
            sp.nftReserves += numTokens;
            sp.init = true;
        }

        require(totalEthRequired == msg.value, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalEthIn = 0;
        uint256 totalEthOut = 0;

        for (uint256 i = 0; i < swaps.length; i++) {
            Swap memory entry = swaps[i];
            Subpool storage sp = _subpools[entry.subpoolId];
            uint256 numTokens = entry.tokens.length;

            // Verify each token
            for (uint256 j = 0; j < entry.tokens.length; j++) {
                require(
                    validateSubpoolToken(entry.tokens[j], sp.merkleRoot),
                    "Invalid tokenId"
                );
            }

            if (entry.isBuy) {
                // Buying NFTs from the pool
                require(sp.nftReserves > numTokens, "Invalid tokenId"); // ensure denominator non‑zero
                uint256 ethIn = (numTokens * sp.ethReserves) / (sp.nftReserves - numTokens);
                totalEthIn += ethIn;

                // Update reserves
                sp.ethReserves += ethIn;
                sp.nftReserves -= numTokens;

                // Transfer NFTs to buyer
                for (uint256 j = 0; j < entry.tokens.length; j++) {
                    ERC721(token).transferFrom(
                        address(this),
                        msg.sender,
                        entry.tokens[j].tokenId
                    );
                }
            } else {
                // Selling NFTs to the pool
                uint256 ethOut = (numTokens * sp.ethReserves) / (sp.nftReserves + numTokens);
                totalEthOut += ethOut;

                // Update reserves
                sp.ethReserves -= ethOut;
                sp.nftReserves += numTokens;

                // Transfer NFTs from seller to pool
                for (uint256 j = 0; j < entry.tokens.length; j++) {
                    ERC721(token).transferFrom(
                        msg.sender,
                        address(this),
                        entry.tokens[j].tokenId
                    );
                }
            }
        }

        require(totalEthIn == msg.value, "Incorrect eth amount");

        if (totalEthOut > 0) {
            payable(msg.sender).transfer(totalEthOut);
        }
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEthOut = 0;

        for (uint256 i = 0; i < lpRemoves.length; i++) {
            LpRemove memory entry = lpRemoves[i];
            Subpool storage sp = _subpools[entry.subpoolId];
            uint256 numTokens = entry.tokens.length;

            // Verify each token
            for (uint256 j = 0; j < entry.tokens.length; j++) {
                require(
                    validateSubpoolToken(entry.tokens[j], sp.merkleRoot),
                    "Invalid tokenId"
                );
            }

            require(sp.nftReserves >= numTokens && sp.nftReserves > 0, "Invalid tokenId");

            // Calculate ETH to return
            uint256 ethOut = (numTokens * sp.ethReserves) / sp.nftReserves;
            totalEthOut += ethOut;

            // Calculate LP tokens to burn
            uint256 totalSupply = sp.lpToken.totalSupply();
            uint256 lpBurn = (totalSupply * numTokens) / sp.nftReserves;
            sp.lpToken.burn(msg.sender, lpBurn);

            // Update reserves
            sp.ethReserves -= ethOut;
            sp.nftReserves -= numTokens;

            // Transfer NFTs back to user
            for (uint256 j = 0; j < entry.tokens.length; j++) {
                ERC721(token).transferFrom(
                    address(this),
                    msg.sender,
                    entry.tokens[j].tokenId
                );
            }
        }

        if (totalEthOut > 0) {
            payable(msg.sender).transfer(totalEthOut);
        }
    }

    function price(uint256 subpoolId) public view returns (uint256) {
        Subpool storage sp = _subpools[subpoolId];
        if (sp.nftReserves == 0) return 0;
        return sp.ethReserves / sp.nftReserves;
    }

    function getBuyInput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage sp = _subpools[subpoolId];
        require(amount < sp.nftReserves, "Invalid tokenId");
        return (amount * sp.ethReserves) / (sp.nftReserves - amount);
    }

    function getSellOutput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage sp = _subpools[subpoolId];
        return (amount * sp.ethReserves) / (sp.nftReserves + amount);
    }

    function validateSubpoolToken(SubpoolToken memory _token, bytes32 _merkleRoot) public pure returns (bool) {
        bytes32 leaf = keccak256(abi.encodePacked(_token.tokenId));
        return MerkleProof.verify(_token.proof, _merkleRoot, leaf);
    }

    /* --------------------------------------------------------------------- */
    /* Helper functions                                                      */
    /* --------------------------------------------------------------------- */

    function _toString(uint256 value) internal pure returns (string memory) {
        // Inspired by OraclizeAPI's implementation - MIT licence
        if (value == 0) {
            return "0";
        }
        uint256 temp = value;
        uint256 digits;
        while (temp != 0) {
            digits++;
            temp /= 10;
        }
        bytes memory buffer = new bytes(digits);
        while (value != 0) {
            digits -= 1;
            buffer[digits] = bytes1(uint8(48 + uint256(value % 10)));
            value /= 10;
        }
        return string(buffer);
    }
}
