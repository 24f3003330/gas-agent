pragma solidity ^0.8.6;
import {ERC721} from "solmate/tokens/ERC721.sol";
import {VanityWallet} from "./VanityWallet.sol";

error VanityCreationError();
contract VanityResolver is ERC721("Vanity Wallets", "VAN") {
    mapping(uint => VanityWallet) public idToVanity;
    uint public totalSupply;

    function mint(bytes32 salt) public payable returns(VanityWallet vanity) {
        bytes memory initCode = _initCode();
        address addr;
        assembly {
            addr := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
        if (addr == address(0)) revert VanityCreationError();

        vanity = VanityWallet(addr);
        uint id = totalSupply++;
        idToVanity[id] = vanity;
        vanity.setOwner(msg.sender);
        _mint(msg.sender, id);
    }

    function tokenURI(uint id) public override view returns(string memory) {
        id;
        return "";
    }

    function transferFrom(address from, address to, uint id) public override virtual {
        // Perform standard ERC721 authorization and ownership checks first,
        // so that unauthorized callers cannot alter the wallet's owner.
        super.transferFrom(from, to, id);
        idToVanity[id].setOwner(to);
    }

    function getExpectedAddress(bytes32 salt) external view returns(address) {
        bytes32 hash = keccak256(
            abi.encodePacked(
                bytes1(0xff),
                address(this),
                salt,
                keccak256(_initCode())
            )
        );
        return address(uint160(uint256(hash)));
    }

    function _initCode() internal view returns(bytes memory) {
        return abi.encodePacked(type(VanityWallet).creationCode, abi.encode(address(this)));
    }
}
