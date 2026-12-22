pragma solidity ^0.8.6;

import {ERC721} from "solmate/tokens/ERC721.sol";
import {VanityWallet} from "./VanityWallet.sol";

/// @notice Thrown when deploying a new VanityWallet fails.
error VanityCreationError();

/// @title VanityResolver
/// @notice Deploys vanity-address wallets with CREATE2 and represents their ownership as NFTs.
/// @dev The owner of each wallet is kept in sync with the owner of the corresponding token.
contract VanityResolver is ERC721("Vanity Wallets", "VAN") {
    /// @notice Wallet instance associated with each token ID.
    mapping(uint => VanityWallet) public idToVanity;

    /// @notice Number of wallets minted, which is also the next token ID.
    uint public totalSupply;

    /// @notice Deploys a new wallet and mints the matching NFT to the caller.
    /// @param salt CREATE2 salt that determines the wallet address.
    /// @return vanity The newly deployed wallet.
    function mint(bytes32 salt) public payable returns (VanityWallet vanity) {
        // A failed `new` reverts by default, so it is caught to surface the custom error.
        try new VanityWallet{salt: salt}(address(this)) returns (VanityWallet deployed) {
            vanity = deployed;
        } catch {
            revert VanityCreationError();
        }
        if (address(vanity) == address(0)) revert VanityCreationError();

        uint id = totalSupply++;
        idToVanity[id] = vanity;

        vanity.setOwner(msg.sender);
        _mint(msg.sender, id);
    }

    /// @notice Returns the metadata URI of a token, which is always empty.
    function tokenURI(uint) public view override returns (string memory) {
        return "";
    }

    /// @notice Transfers a wallet NFT and hands the underlying wallet to the new owner.
    /// @dev The safe transfer functions of the base contract also route through this function.
    /// @param from Current owner of the token.
    /// @param to New owner of the token and wallet.
    /// @param id Token ID to transfer.
    function transferFrom(address from, address to, uint id) public virtual override {
        // Performs all authorization and recipient checks before any external call.
        super.transferFrom(from, to, id);
        idToVanity[id].setOwner(to);
    }

    /// @notice Computes the address a wallet will have if minted with the given salt.
    /// @param salt CREATE2 salt.
    /// @return The deterministic wallet address.
    function getExpectedAddress(bytes32 salt) external view returns (address) {
        bytes32 initCodeHash = keccak256(
            abi.encodePacked(type(VanityWallet).creationCode, abi.encode(address(this)))
        );
        bytes32 digest = keccak256(
            abi.encodePacked(bytes1(0xff), address(this), salt, initCodeHash)
        );
        return address(uint160(uint256(digest)));
    }
}
