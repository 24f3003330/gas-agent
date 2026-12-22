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

    uint256 public immutable subpoolCount;
    address public immutable token;
    mapping(uint256 => Subpool) public _subpools;

    constructor(address _token, bytes32[] memory _merkleRoots) {
        token = _token;
        uint256 length = _merkleRoots.length;
        subpoolCount = length;

        for (uint256 i = 0; i < length;) {
            ERC20MintBurn lpToken = new ERC20MintBurn("lp token", "LPT");

            // the remaining fields are already zero in fresh storage
            Subpool storage subpool = _subpools[i];
            subpool.merkleRoot = _merkleRoots[i];
            subpool.lpToken = lpToken;

            unchecked {
                ++i;
            }
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] calldata lpAdds) public payable {
        uint256 totalRequiredEthInput = 0;
        uint256 length = lpAdds.length;

        for (uint256 i = 0; i < length;) {
            totalRequiredEthInput += _add(lpAdds[i]);

            unchecked {
                ++i;
            }
        }

        // validate enough eth was sent in
        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");
    }

    function swap(Swap[] calldata swaps) public payable {
        uint256 totalRequiredEthInput = 0;
        uint256 totalEthOutput = 0;
        uint256 length = swaps.length;

        for (uint256 i = 0; i < length;) {
            (uint256 ethInput, uint256 ethOutput) = _swap(swaps[i]);
            totalRequiredEthInput += ethInput;
            totalEthOutput += ethOutput;

            unchecked {
                ++i;
            }
        }

        // validate enough eth was sent in
        require(msg.value == totalRequiredEthInput, "Incorrect eth amount");

        // send out any eth from sells
        payable(msg.sender).transfer(totalEthOutput);
    }

    function remove(LpRemove[] calldata lpRemoves) public {
        uint256 totalEthOutput = 0;
        uint256 length = lpRemoves.length;

        for (uint256 i = 0; i < length;) {
            totalEthOutput += _remove(lpRemoves[i]);

            unchecked {
                ++i;
            }
        }

        // send eth to msg.sender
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

    // todo: this can be in a seperate contract that an admin can change
    function validateSubpoolToken(SubpoolToken calldata _token, bytes32 _merkleRoot) public pure returns (bool) {
        bytes32[] calldata proof = _token.proof;
        uint256 tokenId = _token.tokenId;
        bytes32 computedHash;

        // leaf = keccak256(abi.encodePacked(tokenId)), using scratch space
        assembly ("memory-safe") {
            mstore(0x00, tokenId)
            computedHash := keccak256(0x00, 0x20)
        }

        uint256 length = proof.length;
        for (uint256 i = 0; i < length;) {
            bytes32 proofElement = proof[i];

            // sorted pair hashing, identical to MerkleProof
            assembly ("memory-safe") {
                switch lt(computedHash, proofElement)
                case 0 {
                    mstore(0x00, proofElement)
                    mstore(0x20, computedHash)
                }
                default {
                    mstore(0x00, computedHash)
                    mstore(0x20, proofElement)
                }
                computedHash := keccak256(0x00, 0x40)
            }

            unchecked {
                ++i;
            }
        }

        return computedHash == _merkleRoot;
    }

    function _add(LpAdd calldata lpAdd) private returns (uint256 requiredEthInput) {
        Subpool storage subpool = _subpools[lpAdd.subpoolId];
        SubpoolToken[] calldata tokens = lpAdd.tokens;
        uint256 amount = tokens.length;
        uint256 nftReserves = subpool.nftReserves;
        uint256 ethReserves = subpool.ethReserves;
        ERC20MintBurn lpToken = subpool.lpToken;

        // calculate the required eth input and the lp tokens to mint
        uint256 shares;
        if (nftReserves != 0) {
            requiredEthInput = (ethReserves * amount) / nftReserves;
            shares = (lpToken.totalSupply() * amount) / nftReserves;
        } else {
            requiredEthInput = lpAdd.ethAmount;
            shares = requiredEthInput * amount;
        }

        // mint lp tokens to the msg.sender
        lpToken.mint(msg.sender, shares);

        // update the subpool's reserves
        subpool.ethReserves = ethReserves + requiredEthInput;
        subpool.nftReserves = nftReserves + amount;

        subpool.init = true;

        // transfer the tokens in
        _transferTokens(tokens, subpool.merkleRoot, msg.sender, address(this));
    }

    function _swap(Swap calldata swapData) private returns (uint256 ethInput, uint256 ethOutput) {
        Subpool storage subpool = _subpools[swapData.subpoolId];
        SubpoolToken[] calldata tokens = swapData.tokens;
        uint256 amount = tokens.length;
        bool isBuy = swapData.isBuy;
        uint256 nftReserves = subpool.nftReserves;
        uint256 ethReserves = subpool.ethReserves;

        if (isBuy) {
            // calculate the cost
            uint256 newNftReserves = nftReserves - amount;
            ethInput = (amount * ethReserves) / newNftReserves;

            // update the subpool reserves
            subpool.nftReserves = newNftReserves;
            subpool.ethReserves = ethReserves + ethInput;
        } else {
            // calculate the output amount
            uint256 newNftReserves = nftReserves + amount;
            ethOutput = (amount * ethReserves) / newNftReserves;

            // update the subpool reserves
            subpool.nftReserves = newNftReserves;
            subpool.ethReserves = ethReserves - ethOutput;
        }

        // isBuy ? transfer tokens TO msg.sender : transfer tokens FROM msg.sender
        _transferTokens(
            tokens,
            subpool.merkleRoot,
            isBuy ? address(this) : msg.sender,
            isBuy ? msg.sender : address(this)
        );
    }

    function _remove(LpRemove calldata lpRemove) private returns (uint256 ethOutput) {
        Subpool storage subpool = _subpools[lpRemove.subpoolId];
        SubpoolToken[] calldata tokens = lpRemove.tokens;
        uint256 amount = tokens.length;
        uint256 nftReserves = subpool.nftReserves;
        uint256 ethReserves = subpool.ethReserves;

        // calculate the eth output
        ethOutput = (ethReserves * amount) / nftReserves;

        // burn lp tokens from the msg.sender
        ERC20MintBurn lpToken = subpool.lpToken;
        uint256 shares = (lpToken.totalSupply() * amount) / nftReserves;
        lpToken.burn(msg.sender, shares);

        // update the subpool's reserves
        subpool.ethReserves = ethReserves - ethOutput;
        subpool.nftReserves = nftReserves - amount;

        // transfer the tokens out
        _transferTokens(tokens, subpool.merkleRoot, address(this), msg.sender);
    }

    function _transferTokens(SubpoolToken[] calldata tokens, bytes32 merkleRoot, address from, address to) private {
        ERC721 nft = ERC721(token);
        uint256 length = tokens.length;

        for (uint256 i = 0; i < length;) {
            SubpoolToken calldata subpoolToken = tokens[i];

            // validate that the token exists in the subpool's merkle root
            require(validateSubpoolToken(subpoolToken, merkleRoot), "Invalid tokenId");

            nft.transferFrom(from, to, subpoolToken.tokenId);

            unchecked {
                ++i;
            }
        }
    }
}
