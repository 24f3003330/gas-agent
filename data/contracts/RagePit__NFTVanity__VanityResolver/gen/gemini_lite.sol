pragma solidity ^0.8.6;

import {ERC721} from "solmate/tokens/ERC721.sol";
import {VanityWallet} from "./VanityWallet.sol";

error VanityCreationError();

contract VanityResolver is ERC721("Vanity Wallets", "VAN") {
    mapping(uint => VanityWallet) public idToVanity;
    uint public totalSupply;

    function mint(bytes32 salt) public payable returns (VanityWallet vanity) {
        vanity = new VanityWallet{salt: salt}(address(this));
        if (address(vanity) == address(0)) {
            revert VanityCreationError();
        }

        uint id = totalSupply;
        totalSupply++;

        idToVanity[id] = vanity;
        vanity.setOwner(msg.sender);
        _mint(msg.sender, id);
    }

    function tokenURI(uint id) public override view returns (string memory) {
        return "";
    }

    function transferFrom(address from, address to, uint id) public override virtual {
        super.transferFrom(from, to, id);
        idToVanity[id].setOwner(to);
    }

    function getExpectedAddress(bytes32 salt) external view returns (address) {
        bytes memory creationCode = type(VanityWallet).creationCode;
        bytes memory constructorArgs = abi.encode(address(this));
        bytes32 bytecodeHash = keccak256(abi.encodePacked(creationCode, constructorArgs));

        address computedAddress = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(this),
                            salt,
                            bytecodeHash
                        )
                    )
                )
            )
        );

        return computedAddress;
    }
}
