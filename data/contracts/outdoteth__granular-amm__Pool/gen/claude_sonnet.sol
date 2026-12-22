pragma solidity ^0.8.13;

import {MerkleProof} from "openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol";
import {ERC721} from "solmate/tokens/ERC721.sol";
import {ERC20MintBurn} from "./ERC20MintBurn.sol";

/// @title Pool
/// @notice Trades a single ERC721 collection against ETH across Merkle-gated subpools.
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
            _subpools[i] = Subpool({
                merkleRoot: _merkleRoots[i],
                nftReserves: 0,
                ethReserves: 0,
                lpToken: _deployLpToken(),
                init: false
            });
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalEthInput;

        for (uint256 i = 0; i < lpAdds.length; i++) {
            LpAdd memory lpAdd = lpAdds[i];
            Subpool storage subpool = _subpools[lpAdd.subpoolId];
            uint256 amount = lpAdd.tokens.length;
            uint256 nftReserves = subpool.nftReserves;
            ERC20MintBurn lpToken = subpool.lpToken;

            uint256 ethInput;
            uint256 shares;
            if (nftReserves == 0) {
                ethInput = lpAdd.ethAmount;
                shares = ethInput;
            } else {
                ethInput = (subpool.ethReserves * amount) / nftReserves;
                shares = (lpToken.totalSupply() * amount) / nftReserves;
            }

            totalEthInput += ethInput;
            subpool.ethReserves += ethInput;
            subpool.nftReserves = nftReserves + amount;
            subpool.init = true;

            lpToken.mint(msg.sender, shares);
            _transferTokens(lpAdd.tokens, subpool.merkleRoot, msg.sender, address(this));
        }

        require(msg.value == totalEthInput, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalEthInput;
        uint256 totalEthOutput;

        for (uint256 i = 0; i < swaps.length; i++) {
            Swap memory order = swaps[i];
            Subpool storage subpool = _subpools[order.subpoolId];
            uint256 amount = order.tokens.length;

            if (order.isBuy) {
                uint256 ethInput = getBuyInput(order.subpoolId, amount);
                totalEthInput += ethInput;
                subpool.ethReserves += ethInput;
                subpool.nftReserves -= amount;

                _transferTokens(order.tokens, subpool.merkleRoot, address(this), msg.sender);
            } else {
                uint256 ethOutput = getSellOutput(order.subpoolId, amount);
                totalEthOutput += ethOutput;
                subpool.ethReserves -= ethOutput;
                subpool.nftReserves += amount;

                _transferTokens(order.tokens, subpool.merkleRoot, msg.sender, address(this));
            }
        }

        require(msg.value == totalEthInput, "Incorrect eth amount");

        _sendEth(totalEthOutput);
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEthOutput;

        for (uint256 i = 0; i < lpRemoves.length; i++) {
            LpRemove memory lpRemove = lpRemoves[i];
            Subpool storage subpool = _subpools[lpRemove.subpoolId];
            uint256 amount = lpRemove.tokens.length;
            uint256 nftReserves = subpool.nftReserves;
            ERC20MintBurn lpToken = subpool.lpToken;

            uint256 ethOutput = (subpool.ethReserves * amount) / nftReserves;
            uint256 shares = (lpToken.totalSupply() * amount) / nftReserves;

            totalEthOutput += ethOutput;
            subpool.ethReserves -= ethOutput;
            subpool.nftReserves = nftReserves - amount;

            lpToken.burn(msg.sender, shares);
            _transferTokens(lpRemove.tokens, subpool.merkleRoot, address(this), msg.sender);
        }

        _sendEth(totalEthOutput);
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

    /// @dev Deploys an LP token. The name and symbol are appended as constructor
    /// arguments; a constructor that declares no parameters ignores them.
    function _deployLpToken() private returns (ERC20MintBurn) {
        bytes memory initCode =
            abi.encodePacked(type(ERC20MintBurn).creationCode, abi.encode("Pool LP Token", "PLP"));
        address lpToken;

        assembly {
            lpToken := create(0, add(initCode, 0x20), mload(initCode))
            if iszero(lpToken) {
                returndatacopy(0, 0, returndatasize())
                revert(0, returndatasize())
            }
        }

        return ERC20MintBurn(lpToken);
    }

    /// @dev Verifies each token against the subpool root, then moves it.
    function _transferTokens(SubpoolToken[] memory tokens, bytes32 merkleRoot, address from, address to) private {
        ERC721 nft = ERC721(token);

        for (uint256 i = 0; i < tokens.length; i++) {
            require(validateSubpoolToken(tokens[i], merkleRoot), "Invalid tokenId");
            nft.transferFrom(from, to, tokens[i].tokenId);
        }
    }

    /// @dev Sends ETH to the caller. Must be the final interaction of a call.
    function _sendEth(uint256 amount) private {
        if (amount == 0) return;

        (bool success,) = msg.sender.call{value: amount}("");
        require(success, "ETH transfer failed");
    }
}
