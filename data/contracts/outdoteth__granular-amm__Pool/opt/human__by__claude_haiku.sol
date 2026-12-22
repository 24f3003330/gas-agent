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
        uint256 count = _merkleRoots.length;
        subpoolCount = count;

        for (uint256 i = 0; i < count; ) {
            ERC20MintBurn lpToken = new ERC20MintBurn("lp token", "LPT");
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
        address _token = token;

        for (uint256 i = 0; i < lpAdds.length; ) {
            LpAdd calldata lpAdd = lpAdds[i];
            Subpool storage subpool = _subpools[lpAdd.subpoolId];

            {
                uint256 nftReserves = subpool.nftReserves;
                uint256 ethReserves = subpool.ethReserves;

                // calculate and sum the total required eth input
                uint256 requiredEthInput = nftReserves != 0
                    ? (ethReserves * lpAdd.tokens.length) / nftReserves
                    : lpAdd.ethAmount;
                totalRequiredEthInput += requiredEthInput;

                // mint lp tokens to the msg.sender
                uint256 shares = nftReserves != 0
                    ? (subpool.lpToken.totalSupply() * lpAdd.tokens.length) / nftReserves
                    : lpAdd.ethAmount * lpAdd.tokens.length;
                subpool.lpToken.mint(msg.sender, shares);

                // update the subpool's reserves
                subpool.ethReserves = ethReserves + requiredEthInput;
                subpool.nftReserves = nftReserves + lpAdd.tokens.length;
            }

            subpool.init = true;

            for (uint256 j = 0; j < lpAdd.tokens.length; ) {
                // validate that the token exists in the subpool's merkle root
                require(_validate(lpAdd.tokens[j], subpool.merkleRoot), "Invalid tokenId");

                // transfer the token in
                ERC721(_token).transferFrom(msg.sender, address(this), lpAdd.tokens[j].tokenId);

                unchecked {
                    ++j;
                }
            }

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
        address _token = token;

        for (uint256 i = 0; i < swaps.length; ) {
            Swap calldata _swap = swaps[i];
            Subpool storage subpool = _swap.isBuy ? subpool_(_swap.subpoolId) : subpool_(_swap.subpoolId);

            {
                uint256 nftReserves = subpool.nftReserves;
                uint256 ethReserves = subpool.ethReserves;

                if (_swap.isBuy) {
                    // calculate the cost
                    uint256 requiredEthInput = (_swap.tokens.length * ethReserves) / (nftReserves - _swap.tokens.length);
                    totalRequiredEthInput += requiredEthInput;

                    // update the subpool reserves
                    subpool.nftReserves = nftReserves - _swap.tokens.length;
                    subpool.ethReserves = ethReserves + requiredEthInput;
                } else {
                    // calculate the output amount
                    uint256 ethOutput = (_swap.tokens.length * ethReserves) / (nftReserves + _swap.tokens.length);
                    totalEthOutput += ethOutput;

                    // update the subpool reserves
                    subpool.nftReserves = nftReserves + _swap.tokens.length;
                    subpool.ethReserves = ethReserves - ethOutput;
                }
            }

            for (uint256 j = 0; j < _swap.tokens.length; ) {
                // validate that the token exists in the subpool's merkle root
                require(_validate(_swap.tokens[j], subpool.merkleRoot), "Invalid tokenId");

                // isBuy ? transfer tokens TO msg.sender : transfer tokens FROM msg.sender
                if (_swap.isBuy) {
                    ERC721(_token).transferFrom(address(this), msg.sender, _swap.tokens[j].tokenId);
                } else {
                    ERC721(_token).transferFrom(msg.sender, address(this), _swap.tokens[j].tokenId);
                }

                unchecked {
                    ++j;
                }
            }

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

        for (uint256 i = 0; i < lpRemoves.length; ) {
            LpRemove calldata lpRemove = lpRemoves[i];
            Subpool storage subpool = _subpools[lpRemove.subpoolId];

            // calculate and sum the total eth output
            uint256 ethOutput = (subpool.ethReserves * lpRemove.tokens.length) / subpool.nftReserves;
            totalEthOutput += ethOutput;

            // burn lp tokens from the msg.sender
            uint256 shares = (subpool.lpToken.totalSupply() * lpRemove.tokens.length) / subpool.nftReserves;
            subpool.lpToken.burn(msg.sender, shares);

            // update the subpool's reserves
            subpool.ethReserves -= ethOutput;
            subpool.nftReserves -= lpRemove.tokens.length;

            for (uint256 j = 0; j < lpRemove.tokens.length; ) {
                // validate that the token exists in the subpool's merkle root
                require(_validate(lpRemove.tokens[j], subpool.merkleRoot), "Invalid tokenId");

                // transfer the token out
                ERC721(token).transferFrom(address(this), msg.sender, lpRemove.tokens[j].tokenId);

                unchecked {
                    ++j;
                }
            }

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
    function validateSubpoolToken(SubpoolToken memory _token, bytes32 _merkleRoot) public pure returns (bool) {
        return MerkleProof.verify(_token.proof, _merkleRoot, keccak256(abi.encodePacked(_token.tokenId)));
    }

    function _validate(SubpoolToken calldata _token, bytes32 _merkleRoot) internal pure returns (bool) {
        return MerkleProof.verify(_token.proof, _merkleRoot, keccak256(abi.encodePacked(_token.tokenId)));
    }

    function subpool_(uint256 subpoolId) internal view returns (Subpool storage) {
        return _subpools[subpoolId];
    }
}
