// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import "./SwissTournament.sol";
import "./interfaces/IMatchResolver.sol";

/// @title Swiss tournament manager
/// @author @saucepoint <saucepoint@protonmail.com>
/// @notice Instances will be created by the factory. Assumes the provided contract adheres to IMatchResolver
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
        SwissTournament(_winThreshold, _eliminationThreshold, playerIds)
    {
        matchResolver = IMatchResolver(_matchResolver);
        isAdmin[admin] = true;
    }

    function playMatch(
        ResultCounter memory group,
        uint256 matchIndex
    ) internal override advancePlayers(group, matchIndex) {
        Match storage matchup = matches[group.wins][group.losses][matchIndex];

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

    // ------------------------------------
    // ------ Permissions Management ------
    // ------------------------------------

    function addTournamentAdmin(address _newAdmin) public onlyAdmin() {
        isAdmin[_newAdmin] = true;
    }

    function removeTournamentAdmin(address _admin) public onlyAdmin() {
        delete isAdmin[_admin];
    }

    function setAdminSigner(address _adminSigner) public onlyAdmin() {
        adminSigner = _adminSigner;
    }

    // ------------------------
    // ------ Modifiers ------
    // ------------------------

    modifier allowable(bytes32 r, bytes32 s, uint8 v, bytes32 _hash) {
        if (!isAdmin[msg.sender]) {
            require(
                ecrecover(_hash, v, r, s) == adminSigner,
                "Invalid signature"
            );
            require(!signatureUsed[_hash], "Signature used");
            signatureUsed[_hash] = true;
        }
        _;
    }

    modifier onlyAdmin() {
        _checkAdmin();
        _;
    }

    /// @dev Shared authorization check to reduce duplicated bytecode.
    function _checkAdmin() private view {
        require(isAdmin[msg.sender], "Only admin");
    }

    // Gas savings depend on compiler optimizer settings.
    // Compilation, regression tests, and gas benchmarks have not been run.
}
