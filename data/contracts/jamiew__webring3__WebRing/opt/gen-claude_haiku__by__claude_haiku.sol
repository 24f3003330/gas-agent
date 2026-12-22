pragma solidity 0.8.10;

contract WebRing {
    struct Website { address webmaster; uint256 id; address contractAddr; uint256 tokenId; }
    mapping (uint256 => Website) public websites;
    mapping (address => uint256) public owners;
    uint256 public websitesCount;
    event JoinWebRing (address indexed who, uint256 id, address contractAddr, uint256 tokenId);
    event LeaveWebRing (address indexed who);

    function join(address contractAddr, uint256 tokenId) public {
        require(owners[msg.sender] == 0, "you're already a member of the webring");
        require(contractAddr != address(0), "can't add null address");

        uint256 id = websitesCount + 1;
        Website storage site = websites[id];
        site.webmaster = msg.sender;
        site.id = id;
        site.contractAddr = contractAddr;
        site.tokenId = tokenId;
        owners[msg.sender] = id;
        websitesCount = id;

        emit JoinWebRing(msg.sender, id, contractAddr, tokenId);
    }

    function leave() public {
        uint256 id = owners[msg.sender];
        require(id != 0, "you are not a member of the webring");

        delete websites[id];
        delete owners[msg.sender];
        unchecked {
            // websitesCount >= 1 whenever a member exists
            websitesCount = websitesCount - 1;
        }

        emit LeaveWebRing(msg.sender);
    }

    function indexOf(address who) public view returns (uint256) {
        return owners[who];
    }

    function myIndex() public view returns (uint256) {
        return owners[msg.sender];
    }

    function websiteInfo(address who) public returns (uint256, address, uint256) {
        uint256 id = owners[who];
        Website storage site = websites[id];
        return (id, site.contractAddr, site.tokenId);
    }

    function myInfo() public returns (uint256, address, uint256) {
        uint256 id = owners[msg.sender];
        Website storage site = websites[id];
        return (id, site.contractAddr, site.tokenId);
    }

    function contractAddressFor(address who) public view returns (address) {
        return websites[owners[who]].contractAddr;
    }
}
