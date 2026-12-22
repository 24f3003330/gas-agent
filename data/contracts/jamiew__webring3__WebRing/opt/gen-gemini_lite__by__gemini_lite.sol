pragma solidity 0.8.10;

contract WebRing {
    struct Website { address webmaster; uint256 id; address contractAddr; uint256 tokenId; }
    mapping (uint256 => Website) public websites;   // public state variable (getter)
    mapping (address => uint256) public owners;   // public state variable (getter)
    uint256 public websitesCount;   // public state variable (getter)
    
    event JoinWebRing (address indexed who, uint256 id, address contractAddr, uint256 tokenId);
    event LeaveWebRing (address indexed who);

    function join(address contractAddr, uint256 tokenId) public {
        require(owners[msg.sender] == 0, "you're already a member of the webring");
        require(contractAddr != address(0), "can't add null address");

        uint256 newId = websitesCount + 1;
        websitesCount = newId;

        websites[newId] = Website({
            webmaster: msg.sender,
            id: newId,
            contractAddr: contractAddr,
            tokenId: tokenId
        });

        owners[msg.sender] = newId;

        emit JoinWebRing(msg.sender, newId, contractAddr, tokenId);
    }

    function leave() public {
        uint256 id = owners[msg.sender];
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
        return owners[msg.sender];
    }

    function websiteInfo(address who) public view returns (uint256, address, uint256) {
        Website memory site = websites[owners[who]];
        return (site.id, site.contractAddr, site.tokenId);
    }

    function myInfo() public view returns (uint256, address, uint256) {
        Website memory site = websites[owners[msg.sender]];
        return (site.id, site.contractAddr, site.tokenId);
    }

    function contractAddressFor(address who) public view returns (address) {
        return websites[owners[who]].contractAddr;
    }
}
