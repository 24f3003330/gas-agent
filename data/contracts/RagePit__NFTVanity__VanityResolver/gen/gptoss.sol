pragma solidity ^0.8.6;

import {ERC721} from "solmate/tokens/ERC721.sol";
import {VanityWallet} from "./VanityWallet.sol";

error VanityCreationError();

contract VanityResolver is ERC721("Vanity Wallets", "VAN") {
    // Mapping from token ID to the deployed VanityWallet contract
    mapping(uint256 => VanityWallet) public idToVanity;

    // Counter for minted tokens (also serves as next token ID)
    uint256 public totalSupply;

    /// @notice Deploy a new VanityWallet using CREATE2 and mint an NFT representing it.
    /// @param salt The salt used for deterministic deployment.
    /// @return vanity The newly deployed VanityWallet contract instance.
    function mint(bytes32 salt) public payable returns (VanityWallet vanity) {
        // Deploy the wallet with CREATE2, passing this resolver's address to the constructor.
        try new VanityWallet{salt: salt}(address(this)) returns (VanityWallet v) {
            vanity = v;
        } catch {
            revert VanityCreationError();
        }

        // Defensive check – should never be zero, but keep spec compliance.
        if (address(vanity) == address(0)) {
            revert VanityCreationError();
        }

        // Synchronize ownership inside the wallet.
        vanity.setOwner(msg.sender);

        // Record the wallet and mint the NFT.
        uint256 tokenId = totalSupply;
        totalSupply = totalSupply + 1;
        idToVanity[tokenId] = vanity;
        _mint(msg.sender, tokenId);
    }

    /// @notice Returns the metadata URI for a token. Always empty per spec.
    function tokenURI(uint256) public pure override returns (string memory) {
        return "";
    }

    /// @notice Transfer the NFT and update the underlying wallet's owner.
    function transferFrom(
        address from,
        address to,
        uint256 id
    ) public override virtual {
        // Standard ERC721 checks.
        require(_isApprovedOrOwner(msg.sender, id), "ERC721: transfer caller is not owner nor approved");
        require(ownerOf[id] == from, "ERC721: transfer from incorrect owner");
        require(to != address(0), "ERC721: transfer to the zero address");

        // Update the wallet's internal owner record.
        VanityWallet wallet = idToVanity[id];
        wallet.setOwner(to);

        // Perform the ERC721 transfer.
        _transfer(from, to, id);
    }

    /// @notice Compute the deterministic address of a VanityWallet deployed with a given salt.
    /// @param salt The salt used for CREATE2 deployment.
    /// @return predicted The address that would be created.
    function getExpectedAddress(bytes32 salt) external view returns (address predicted) {
        bytes memory creationCode = abi.encodePacked(
            type(VanityWallet).creationCode,
            abi.encode(address(this))
        );
        bytes32 codeHash = keccak256(creationCode);
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                salt,
                codeHash
            )
        );
        predicted = address(uint160(uint256(hash)));
    }
}
