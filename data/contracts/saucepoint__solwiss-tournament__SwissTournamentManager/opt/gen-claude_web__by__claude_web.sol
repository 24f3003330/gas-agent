// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import "./SwissTournament.sol";
import "./interfaces/IMatchResolver.sol";

contract SwissTournamentManager is SwissTournament {
    mapping(address => bool) public isAdmin;
    mapping(bytes32 => bool) public signatureUsed;

    address public adminSigner;
    address private immutable matchResolver;

    constructor(
        address admin,
        address _matchResolver,
        uint128 _winThreshold,
        uint128 _eliminationThreshold,
        uint64[] memory playerIds
    ) SwissTournament(_winThreshold, _eliminationThreshold, playerIds) {
        matchResolver = _matchResolver;
        isAdmin[admin] = true;
    }

    modifier onlyAdmin() {
        require(isAdmin[msg.sender], "Only admin");
        _;
    }

    modifier allowable(
        bytes32 r,
        bytes32 s,
        uint8 v,
        bytes32 _hash
    ) {
        if (!isAdmin[msg.sender]) {
            address signer = adminSigner;

            require(
                signer != address(0) &&
                    ecrecover(_hash, v, r, s) == signer,
                "Invalid signature"
            );

            require(!signatureUsed[_hash], "Signature used");

            signatureUsed[_hash] = true;
        }

        _;
    }

    function playMatch(
        ResultCounter memory group,
        uint256 matchIndex
    ) internal override advancePlayers(group, matchIndex) {
        Match storage currentMatch =
            matches[group.wins][group.losses][matchIndex];

        uint64 winnerId = IMatchResolver(matchResolver).matchup(
            currentMatch.player0,
            currentMatch.player1
        );

        require(winnerId != 0, "Winner or playerId cannot be 0");

        currentMatch.winnerId = winnerId;
        currentMatch.played = true;
    }

    function playNextMatch(
        bytes32 r,
        bytes32 s,
        uint8 v,
        bytes32 _hash
    ) external allowable(r, s, v, _hash) {
        _playNextMatch();
    }

    function addTournamentAdmin(
        address _newAdmin
    ) external onlyAdmin {
        isAdmin[_newAdmin] = true;
    }

    function removeTournamentAdmin(
        address _admin
    ) external onlyAdmin {
        isAdmin[_admin] = false;
    }

    function setAdminSigner(
        address _adminSigner
    ) external onlyAdmin {
        adminSigner = _adminSigner;
    }
}
