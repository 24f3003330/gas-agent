pragma solidity ^0.8.13;

import "./SwissTournament.sol";
import "./interfaces/IMatchResolver.sol";

contract SwissTournamentManager is SwissTournament {
    mapping(address => bool) public isAdmin;
    mapping(bytes32 => bool) public signatureUsed;
    address public adminSigner;

    IMatchResolver internal matchResolver;

    modifier onlyAdmin() {
        require(isAdmin[msg.sender], "Only admin");
        _;
    }

    modifier allowable(bytes32 r, bytes32 s, uint8 v, bytes32 _hash) {
        if (!isAdmin[msg.sender]) {
            address signer = ecrecover(_hash, v, r, s);
            require(signer != address(0) && signer == adminSigner, "Invalid signature");
            require(!signatureUsed[_hash], "Signature used");
            signatureUsed[_hash] = true;
        }
        _;
    }

    constructor(
        address admin,
        address _matchResolver,
        uint128 _winThreshold,
        uint128 _eliminationThreshold,
        uint64[] memory playerIds
    ) SwissTournament(_winThreshold, _eliminationThreshold, playerIds) {
        matchResolver = IMatchResolver(_matchResolver);
        isAdmin[admin] = true;
    }

    function playMatch(
        uint128 wins,
        uint128 losses,
        uint64 matchIndex
    ) internal override advancePlayers(wins, losses, matchIndex) {
        Match storage matchRecord = matches[wins][losses][matchIndex];
        uint64 winner = matchResolver.matchup(matchRecord.player1Id, matchRecord.player2Id);
        require(winner != 0, "Winner or playerId cannot be 0");
        matchRecord.winnerId = winner;
        matchRecord.played = true;
    }

    function playNextMatch(
        bytes32 r,
        bytes32 s,
        uint8 v,
        bytes32 _hash
    ) public allowable(r, s, v, _hash) {
        _playNextMatch();
    }

    function addTournamentAdmin(address _newAdmin) public onlyAdmin {
        isAdmin[_newAdmin] = true;
    }

    function removeTournamentAdmin(address _admin) public onlyAdmin {
        isAdmin[_admin] = false;
    }

    function setAdminSigner(address _adminSigner) public onlyAdmin {
        adminSigner = _adminSigner;
    }
}
