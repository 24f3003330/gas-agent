// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

contract WebRing {

    struct Website {
        address webmaster;
        uint256 id;
        address contractAddr;
        uint256 tokenId; // optional
    }

    mapping (uint256 => Website) public websites;
    mapping (address => uint256) public owners;
    uint256 public websitesCount;

    event JoinWebRing (address indexed who, uint256 id, address contractAddr, uint256 tokenId);
    event LeaveWebRing (address indexed who);

    function join(address contractAddr, uint256 tokenId) public {
        uint256 existingId = owners[msg.sender];
        require(existingId == 0, "you're already a member of the webring");
        require(contractAddr != address(0), "can't add null address");

        uint256 id = websitesCount + 1;

        websites[id] = Website({
            webmaster: msg.sender,
            id: id,
            contractAddr: contractAddr,
            tokenId: tokenId
        });

        owners[msg.sender] = id;

        unchecked { websitesCount = id; }

        emit JoinWebRing(msg.sender, id, contractAddr, tokenId);
    }

    function leave() public {
        uint256 id = owners[msg.sender];
        require(id != 0, "you are not a member of the webring");

        delete websites[id];
        delete owners[msg.sender];

        unchecked { --websitesCount; }

        emit LeaveWebRing(msg.sender);
    }

    function indexOf(address who) public view returns (uint256) {
        return owners[who];
    }

    function myIndex() public view returns (uint256) {
        return owners[msg.sender];
    }

    function websiteInfo(address who) public view returns (uint256, address, uint256) {
        uint256 id = owners[who];
        Website storage website = websites[id];
        return (website.id, website.contractAddr, website.tokenId);
    }

    function myInfo() public view returns (uint256, address, uint256) {
        return websiteInfo(msg.sender);
    }

    function contractAddressFor(address who) public view returns (address) {
        return websites[owners[who]].contractAddr;
    }

}
