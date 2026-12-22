pragma solidity ^0.8.13;
import {MerkleProof} from "openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol";
import {ERC721} from "solmate/tokens/ERC721.sol";
import {ERC20MintBurn} from "./ERC20MintBurn.sol";

contract Pool {
    struct Subpool { bytes32 merkleRoot; uint256 nftReserves; uint256 ethReserves; ERC20MintBurn lpToken; bool init; }
    struct SubpoolToken { uint256 tokenId; bytes32[] proof; }
    struct LpAdd { SubpoolToken[] tokens; uint256 subpoolId; uint256 ethAmount; }
    struct Swap { SubpoolToken[] tokens; uint256 subpoolId; bool isBuy; }
    struct LpRemove { SubpoolToken[] tokens; uint256 subpoolId; }

    uint256 public subpoolCount;
    address public token;
    mapping(uint256 => Subpool) public _subpools;

    constructor(address _token, bytes32[] memory _merkleRoots) {
        token = _token;
        uint256 len = _merkleRoots.length;
        subpoolCount = len;
        for (uint256 i = 0; i < len; ++i) {
            Subpool storage sp = _subpools[i];
            sp.merkleRoot = _merkleRoots[i];
            sp.lpToken = new ERC20MintBurn("LP Token", "LP");
            sp.init = false;
        }
    }

    function subpools(uint256 id) public view returns (Subpool memory) {
        return _subpools[id];
    }

    function add(LpAdd[] memory lpAdds) public payable {
        uint256 totalEth = 0;
        for (uint256 i = 0; i < lpAdds.length; ++i) {
            totalEth += _addSubpool(lpAdds[i]);
        }
        require(msg.value == totalEth, "Incorrect eth amount");
    }

    function swap(Swap[] memory swaps) public payable {
        uint256 totalBuyEth = 0;
        uint256 totalSellEth = 0;
        for (uint256 i = 0; i < swaps.length; ++i) {
            (uint256 ethIn, uint256 ethOut) = _swapSubpool(swaps[i]);
            totalBuyEth += ethIn;
            totalSellEth += ethOut;
        }
        require(msg.value == totalBuyEth, "Incorrect eth amount");
        _sendEth(totalSellEth);
    }

    function remove(LpRemove[] memory lpRemoves) public {
        uint256 totalEth = 0;
        for (uint256 i = 0; i < lpRemoves.length; ++i) {
            totalEth += _removeSubpool(lpRemoves[i]);
        }
        _sendEth(totalEth);
    }

    function price(uint256 subpoolId) public view returns (uint256) {
        Subpool storage sp = _subpools[subpoolId];
        return sp.ethReserves / sp.nftReserves;
    }

    function getBuyInput(uint256 subpoolId, uint256 amount) public view returns (uint256) {
        Subpool storage sp = _subpools[subpoolId];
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

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _validateTokens(SubpoolToken[] memory tokens, bytes32 merkleRoot) internal pure {
        for (uint256 i = 0; i < tokens.length; ++i) {
            require(validateSubpoolToken(tokens[i], merkleRoot), "Invalid tokenId");
        }
    }

    function _transferNFTsIn(SubpoolToken[] memory tokens) internal {
        ERC721 nft = ERC721(token);
        for (uint256 i = 0; i < tokens.length; ++i) {
            nft.transferFrom(msg.sender, address(this), tokens[i].tokenId);
        }
    }

    function _transferNFTsOut(SubpoolToken[] memory tokens) internal {
        ERC721 nft = ERC721(token);
        for (uint256 i = 0; i < tokens.length; ++i) {
            nft.transferFrom(address(this), msg.sender, tokens[i].tokenId);
        }
    }

    function _sendEth(uint256 amount) internal {
        if (amount > 0) {
            (bool ok, ) = payable(msg.sender).call{value: amount}("");
            require(ok);
        }
    }

    function _addSubpool(LpAdd memory a) internal returns (uint256 ethIn) {
        Subpool storage sp = _subpools[a.subpoolId];
        uint256 n = a.tokens.length;

        _validateTokens(a.tokens, sp.merkleRoot);

        uint256 lpAmount;
        if (sp.nftReserves == 0) {
            ethIn = a.ethAmount;
            lpAmount = a.ethAmount;
        } else {
            ethIn = (sp.ethReserves * n) / sp.nftReserves;
            lpAmount = (sp.lpToken.totalSupply() * n) / sp.nftReserves;
        }

        sp.init = true;
        sp.ethReserves += ethIn;
        sp.nftReserves += n;

        sp.lpToken.mint(msg.sender, lpAmount);
        _transferNFTsIn(a.tokens);
    }

    function _swapSubpool(Swap memory s) internal returns (uint256 ethIn, uint256 ethOut) {
        Subpool storage sp = _subpools[s.subpoolId];
        uint256 n = s.tokens.length;

        _validateTokens(s.tokens, sp.merkleRoot);

        if (s.isBuy) {
            ethIn = getBuyInput(s.subpoolId, n);
            sp.ethReserves += ethIn;
            sp.nftReserves -= n;
            _transferNFTsOut(s.tokens);
        } else {
            ethOut = getSellOutput(s.subpoolId, n);
            sp.nftReserves += n;
            sp.ethReserves -= ethOut;
            _transferNFTsIn(s.tokens);
        }
    }

    function _removeSubpool(LpRemove memory r) internal returns (uint256 ethOut) {
        Subpool storage sp = _subpools[r.subpoolId];
        uint256 n = r.tokens.length;

        _validateTokens(r.tokens, sp.merkleRoot);

        ethOut = (sp.ethReserves * n) / sp.nftReserves;
        uint256 lpBurn = (sp.lpToken.totalSupply() * n) / sp.nftReserves;

        sp.ethReserves -= ethOut;
        sp.nftReserves -= n;

        sp.lpToken.burn(msg.sender, lpBurn);
        _transferNFTsOut(r.tokens);
    }
}
