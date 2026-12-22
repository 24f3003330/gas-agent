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
        require(owners[msg.sender] == 0, "you're already a member of the webring");
        require(contractAddr != address(0), "can't add null address");

        // The count tracks the number of members, so it cannot realistically overflow.
        uint256 id;
        unchecked {
            id = websitesCount + 1;
        }

        Website storage site = websites[id];
        site.webmaster = msg.sender;
        site.id = id;
        site.contractAddr = contractAddr;
        site.tokenId = tokenId;

        owners[msg.sender] = id;
        websitesCount = id;

        emit JoinWebRing(msg.sender, id, contractAddr, tokenId);
    }

    /// @notice Removes the caller from the webring.
    function leave() public {
        uint256 id = owners[msg.sender];
        require(id != 0, "you are not a member of the webring");

        delete websites[id];
        delete owners[msg.sender];
        // A caller with a non-zero ID is a counted member, so this cannot underflow.
        unchecked {
            --websitesCount;
        }

        emit LeaveWebRing(msg.sender);
    }

    /// @notice Returns the ID of `who`, or 0 if not a member.
    function indexOf(address who) public view returns (uint256) {
        return owners[who];
    }

    /// @notice Returns the caller's ID, or 0 if not a member.
    function myIndex() public view returns (uint256) {
        return owners[msg.sender];
    }

    /// @notice Returns the ID, contract address and token ID registered for `who`.
    /// @dev Returns zeros for non-members. Not `view`, to preserve the required interface.
    function websiteInfo(address who) public returns (uint256, address, uint256) {
        Website storage site = websites[owners[who]];
        return (site.id, site.contractAddr, site.tokenId);
    }

    /// @notice Returns the caller's ID, contract address and token ID.
    /// @dev Returns zeros for non-members. Not `view`, to preserve the required interface.
    function myInfo() public returns (uint256, address, uint256) {
        return websiteInfo(msg.sender);
    }

    /// @notice Returns the contract address registered for `who`, or zero if not a member.
    function contractAddressFor(address who) public view returns (address) {
        return websites[owners[who]].contractAddr;
    }
}
