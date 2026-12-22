pragma solidity 0.8.10;

contract WebRing {
    struct Website {
        address webmaster;
        uint256 id;
        address contractAddr;
        uint256 tokenId;
    }

    mapping(uint256 => Website) public websites;
    mapping(address => uint256) public owners;
    uint256 public websitesCount;

    event JoinWebRing(address indexed who, uint256 id, address contractAddr, uint256 tokenId);
    event LeaveWebRing(address indexed who);

    function join(address contractAddr, uint256 tokenId) public {
        require(indexOf(msg.sender) == 0, "you're already a member of the webring");
        require(contractAddr != address(0), "can't add null address");

        uint256 id = websitesCount + 1;
        websites[id] = Website(msg.sender, id, contractAddr, tokenId);
        owners[msg.sender] = id;
        websitesCount += 1;

        emit JoinWebRing(msg.sender, id, contractAddr, tokenId);
    }

    function leave() public {
        uint256 id = indexOf(msg.sender);
        require(id != 0, "you are not a member of the webring");

        delete websites[id];
        delete owners[msg.sender];
        websitesCount -= 1;

        emit LeaveWebRing(msg.sender);
    }

    function indexOf(address who) public view returns (uint256) {
        return owners[who];
    }

    function myIndex() public view returns (uint256) {
        return indexOf(msg.sender);
    }

    function websiteInfo(address who) public returns (uint256, address, uint256) {
        Website storage website = websites[indexOf(who)];
        return (website.id, website.contractAddr, website.tokenId);
    }

    function myInfo() public returns (uint256, address, uint256) {
        Website storage website = websites[myIndex()];
        return (website.id, website.contractAddr, website.tokenId);
    }

    function contractAddressFor(address who) public view returns (address) {
        return websites[indexOf(who)].contractAddr;
    }
}
