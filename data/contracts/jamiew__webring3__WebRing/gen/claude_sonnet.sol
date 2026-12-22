pragma solidity 0.8.10;

/// @title WebRing
/// @notice Registry of websites, each identified by its webmaster's address.
/// @dev WARNING: as specified, a new ID is `websitesCount + 1`. IDs are therefore NOT unique
/// once a member other than the most recent ID holder has left. The next `join` can reuse an
/// active member's ID and overwrite that member's record, leaving both addresses mapped to it.
/// Either of them leaving then deletes the shared record. Guaranteeing unique IDs would require
/// a separate, never-decremented ID counter.
contract WebRing {
    struct Website {
        address webmaster;
        uint256 id;
        address contractAddr;
        uint256 tokenId;
    }

    /// @notice Website records by ID.
    mapping(uint256 => Website) public websites;
    /// @notice Website ID by member address (0 means not a member).
    mapping(address => uint256) public owners;
    /// @notice Number of currently registered members.
    uint256 public websitesCount;

    event JoinWebRing(address indexed who, uint256 id, address contractAddr, uint256 tokenId);
    event LeaveWebRing(address indexed who);

    /// @notice Registers the caller as a member of the webring.
    /// @param contractAddr Contract associated with the website (informational, must be non-zero).
    /// @param tokenId Optional token identifier (informational).
    function join(address contractAddr, uint256 tokenId) public {
        require(indexOf(msg.sender) == 0, "you're already a member of the webring");
        require(contractAddr != address(0), "can't add null address");

        uint256 id = websitesCount + 1;
        websites[id] = Website({webmaster: msg.sender, id: id, contractAddr: contractAddr, tokenId: tokenId});
        owners[msg.sender] = id;
        websitesCount = id;

        emit JoinWebRing(msg.sender, id, contractAddr, tokenId);
    }

    /// @notice Removes the caller from the webring.
    function leave() public {
        uint256 id = indexOf(msg.sender);
        require(id != 0, "you are not a member of the webring");

        delete websites[id];
        delete owners[msg.sender];
        websitesCount -= 1;

        emit LeaveWebRing(msg.sender);
    }

    /// @notice Returns the ID of `who`, or 0 if not a member.
    function indexOf(address who) public view returns (uint256) {
        return owners[who];
    }

    /// @notice Returns the caller's ID, or 0 if not a member.
    function myIndex() public view returns (uint256) {
        return indexOf(msg.sender);
    }

    /// @notice Returns the ID, contract address and token ID registered for `who`.
    /// @dev Returns zeros for non-members. Not `view`, to preserve the required interface.
    function websiteInfo(address who) public returns (uint256, address, uint256) {
        Website storage site = websites[indexOf(who)];
        return (site.id, site.contractAddr, site.tokenId);
    }

    /// @notice Returns the caller's ID, contract address and token ID.
    /// @dev Returns zeros for non-members. Not `view`, to preserve the required interface.
    function myInfo() public returns (uint256, address, uint256) {
        return websiteInfo(msg.sender);
    }

    /// @notice Returns the contract address registered for `who`, or zero if not a member.
    function contractAddressFor(address who) public view returns (address) {
        return websites[indexOf(who)].contractAddr;
    }
}
