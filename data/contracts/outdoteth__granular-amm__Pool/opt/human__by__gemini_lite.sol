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
    address public token;
    mapping(uint256 => Subpool) public _subpools;

    constructor(address _token, bytes32[] memory _merkleRoots) {
        token = _token;
        uint256 length = _merkleRoots.length;
        subpoolCount = length;

        for (uint256 i = 0; i < length;) {
            ERC20MintBurn lpToken = new ERC20MintBurn("lp token", "LPT");
            _subpools[i] =
                Subpool({merkleRoot: _merkleRoots[i], ethReserves: 0, nftReserves: 0, lpToken: lpToken, init: false});
            unchecked { ++i; }
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalRequiredEthInput = 0;
        address _token = token;
        address sender = msg.sender;

        uint256 lpAddsLength = lpAdds.length;
        for (uint256 i = 0; i < lpAddsLength;) {
            LpAdd memory lpAdd = lpAdds[i];
            Subpool storage subpool = _subpools[lpAdd.subpoolId];

            uint256 tokensLength = lpAdd.tokens.length;
            uint256 nftReserves = subpool.nftReserves;
            uint256 ethReserves = subpool.ethReserves;

            // calculate and sum the total required eth input
            uint256 requiredEthInput =
                nftReserves != 0
                ? (ethReserves * tokensLength) / nftReserves
                : lpAdd.ethAmount;
            totalRequiredEthInput += requiredEthInput;

            // mint lp tokens to the msg.sender
            uint256 shares =
                nftReserves != 0
                ? (subpool.lpToken.totalSupply() * tokensLength) / nftReserves
                : lpAdd.ethAmount * tokensLength;
            subpool.lpToken.mint(sender, shares);

            // update the subpool's reserves
            subpool.ethReserves = ethReserves + requiredEthInput;
            subpool.nftReserves = nftReserves + tokensLength;

            subpool.init = true;

            bytes32 merkleRoot = subpool.merkleRoot;
            for (uint256 j = 0; j < tokensLength;) {
                SubpoolToken memory tok = lpAdd.tokens[j];
                // validate that the token exists in the subpool's merkle root
                require(validateSubpoolToken(tok, merkleRoot), "Invalid tokenId");

                // transfer the token in
                ERC721(_token).transferFrom(sender, address(this), tok.tokenId);
                unchecked { ++j; }
            }
            unchecked { ++i; }
        }

        // validate enough eth was sent in
        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalRequiredEthInput = 0;
        uint256 totalEthOutput = 0;
        address _token = token;
        address sender = msg.sender;

        uint256 swapsLength = swaps.length;
        for (uint256 i = 0; i < swapsLength;) {
            Swap memory _swap = swaps[i];
            Subpool storage subpool = _subpools[_swap.subpoolId];
            uint256 tokensLength = _swap.tokens.length;
            bool isBuy = _swap.isBuy;

            if (isBuy) {
                // calculate the cost
                uint256 requiredEthInput = getBuyInput(_swap.subpoolId, tokensLength);
                totalRequiredEthInput += requiredEthInput;

                // update the subpool reserves
                subpool.nftReserves -= tokensLength;
                subpool.ethReserves += requiredEthInput;
            } else {
                // calculate the output amount
                uint256 ethOutput = getSellOutput(_swap.subpoolId, tokensLength);
                totalEthOutput += ethOutput;

                // update the subpool reserves
                subpool.nftReserves += tokensLength;
                subpool.ethReserves -= ethOutput;
            }

            bytes32 merkleRoot = subpool.merkleRoot;
            for (uint256 j = 0; j < tokensLength;) {
                SubpoolToken memory tok = _swap.tokens[j];
                // validate that the token exists in the subpool's merkle root
                require(validateSubpoolToken(tok, merkleRoot), "Invalid tokenId");

                // isBuy ? transfer tokens TO msg.sender : transfer tokens FROM msg.sender
                if (isBuy) {
                    ERC721(_token).transferFrom(address(this), sender, tok.tokenId);
                } else {
                    ERC721(_token).transferFrom(sender, address(this), tok.tokenId);
                }
                unchecked { ++j; }
            }
            unchecked { ++i; }
        }

        // validate enough eth was sent in
        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");

        // send out any eth from sells
        if (totalEthOutput != 0) {
            payable(sender).transfer(totalEthOutput);
        }
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEthOutput = 0;
        address _token = token;
        address sender = msg.sender;

        uint256 lpRemovesLength = lpRemoves.length;
        for (uint256 i = 0; i < lpRemovesLength;) {
            LpRemove memory lpRemove = lpRemoves[i];
            Subpool storage subpool = _subpools[lpRemove.subpoolId];
            uint256 tokensLength = lpRemove.tokens.length;
            uint256 ethReserves = subpool.ethReserves;
            uint256 nftReserves = subpool.nftReserves;

            // calculate and sum the total eth output
            uint256 ethOutput = (ethReserves * tokensLength) / nftReserves;
            totalEthOutput += ethOutput;

            // burn lp tokens from the msg.sender
            uint256 shares = (subpool.lpToken.totalSupply() * tokensLength) / nftReserves;
            subpool.lpToken.burn(sender, shares);

            // update the subpool's reserves
            subpool.ethReserves = ethReserves - ethOutput;
            subpool.nftReserves = nftReserves - tokensLength;

            bytes32 merkleRoot = subpool.merkleRoot;
            for (uint256 j = 0; j < tokensLength;) {
                SubpoolToken memory tok = lpRemove.tokens[j];
                // validate that the token exists in the subpool's merkle root
                require(validateSubpoolToken(tok, merkleRoot), "Invalid tokenId");

                // transfer the token out
                ERC721(_token).transferFrom(address(this), sender, tok.tokenId);
                unchecked { ++j; }
            }
            unchecked { ++i; }
        }

        // send eth to msg.sender
        if (totalEthOutput != 0) {
            payable(sender).transfer(totalEthOutput);
        }
    }

    function price(uint256 subpoolId) public view returns (uint256) {
        Subpool memory subpool = _subpools[subpoolId];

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
