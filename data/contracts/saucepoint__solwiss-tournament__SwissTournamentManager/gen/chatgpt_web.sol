// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import "./SwissTournament.sol";
import "./interfaces/IMatchResolver.sol";

contract SwissTournamentManager is SwissTournament {
    mapping(address => bool) public isAdmin;
    mapping(bytes32 => bool) public signatureUsed;

    address public adminSigner;

    IMatchResolver matchResolver;

    constructor(
        address admin,
        address _matchResolver,
        uint128 _winThreshold,
        uint128 _eliminationThreshold,
        uint64[] memory playerIds
    )
        SwissTournament(
            _winThreshold,
            _eliminationThreshold,
            playerIds
        )
    {
        matchResolver = IMatchResolver(_matchResolver);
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
    )
        internal
        override
        advancePlayers(group, matchIndex)
    {
        Match storage matchup = matches[group.wins][group.losses][
            matchIndex
        ];

        uint64 winnerId = matchResolver.matchup(
            matchup.player0,
            matchup.player1
        );

        require(winnerId != 0, "Winner or playerId cannot be 0");

        matchup.winnerId = winnerId;
        matchup.played = true;
    }

    function playNextMatch(
        bytes32 r,
        bytes32 s,
        uint8 v,
        bytes32 _hash
    ) public allowable(r, s, v, _hash) {
        _playNextMatch();
    }

    function addTournamentAdmin(
        address _newAdmin
    ) public onlyAdmin() {
        isAdmin[_newAdmin] = true;
    }

    function removeTournamentAdmin(
        address _admin
    ) public onlyAdmin() {
        delete isAdmin[_admin];
    }

    function setAdminSigner(
        address _adminSigner
    ) public onlyAdmin() {
        adminSigner = _adminSigner;
    }
}

// Implementation notes:
// Signature verification uses the supplied hash directly.
// A zero adminSigner explicitly disables signature-based access.
// Match winner membership validation is delegated to the base contract.
// Compilation and existing project tests have not been run.
