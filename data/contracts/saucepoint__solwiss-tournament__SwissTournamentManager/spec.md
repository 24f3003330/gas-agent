1. Purpose of the Contract
The SwissTournamentManager contract manages the progression of a Swiss-system tournament by resolving match outcomes through an external contract and updating player standings. It extends the base SwissTournament logic to integrate with a specific match resolution mechanism and enforces access control for administrative actions and match execution. The contract ensures that matches are played only once and that administrative privileges are strictly managed via a whitelist and signature verification.

2. State Variables
The contract maintains the following state:
- A mapping from Ethereum addresses to boolean values indicating whether an address is an authorized administrator.
- A mapping from bytes32 hashes to boolean values indicating whether a specific signature hash has already been used.
- An address representing the authorized signer for administrative actions when the caller is not an administrator.
- An address representing the external contract that resolves match winners, which must implement the IMatchResolver interface.
- All state variables inherited from the SwissTournament base contract, including tournament configuration (win threshold, elimination threshold), player lists, and match records.

3. Functions and Constructor

Constructor
- Description: Initializes the contract with an administrator address, a match resolver address, tournament thresholds, and a list of player IDs.
- Caller: Any address (typically a factory).
- Revert Conditions: Inherits revert conditions from the SwissTournament constructor (e.g., invalid thresholds or player list issues).
- State Changes:
  - Sets the matchResolver to the provided address.
  - Marks the provided admin address as an administrator in the isAdmin mapping.
  - Initializes the base SwissTournament state with the provided win threshold, elimination threshold, and player IDs.
- Events: Inherits events from the SwissTournament constructor.
- Return Values: None.
- Edge Cases: If the match resolver address does not implement the IMatchResolver interface, subsequent calls to playMatch will fail when interacting with it.

playMatch (Internal)
- Description: Resolves a specific match by calling the external match resolver and updates the match record. This function is an override of the base contract's internal playMatch function.
- Caller: Internal only, called by the base contract's logic when a match is triggered.
- Revert Conditions:
  - Reverts with the string "Winner or playerId cannot be 0" if the match resolver returns 0 as the winner ID.
  - Inherits revert conditions from the advancePlayers modifier (e.g., if the match has already been played or if the group/match index is invalid).
- State Changes:
  - Retrieves the match record for the specified group (wins/losses) and match index.
  - Calls the matchResolver's matchup function with the two player IDs from the match record to determine the winner.
  - Updates the match record's winnerId to the returned winner ID.
  - Sets the match record's played flag to true.
  - The advancePlayers modifier handles advancing the players to the next group based on the result.
- Events: Inherits events from the base contract's match progression logic.
- Return Values: None.
- Edge Cases: The match resolver must return a non-zero player ID that corresponds to one of the two players in the match. If it returns an ID not in the match, the base contract's advancePlayers logic may behave unexpectedly or revert depending on its implementation.

playNextMatch (Public)
- Description: Triggers the execution of the next pending match in the tournament.
- Caller: Any address, but subject to the allowable modifier.
- Revert Conditions:
  - If the caller is not an administrator:
    - Reverts with "Invalid signature" if the recovered signer from the provided signature (r, s, v) and hash does not match the adminSigner address.
    - Reverts with "Signature used" if the provided hash has already been marked as used in the signatureUsed mapping.
  - Inherits revert conditions from the base contract's _playNextMatch function (e.g., if no matches are pending or if the tournament is finished).
- State Changes:
  - If the caller is not an administrator, marks the provided hash as used in the signatureUsed mapping.
  - Executes the base contract's _playNextMatch logic, which calls playMatch for the next pending match.
- Events: Inherits events from the base contract's match execution.
- Return Values: None.
- Edge Cases: The signature must be valid and unused. The hash must correspond to the intended action. If the adminSigner is not set, non-admin calls will always revert with "Invalid signature".

addTournamentAdmin (Public)
- Description: Adds a new address to the list of authorized administrators.
- Caller: Only addresses marked as administrators in the isAdmin mapping.
- Revert Conditions:
  - Reverts with "Only admin" if the caller is not an administrator.
- State Changes:
  - Sets the isAdmin mapping for the new admin address to true.
- Events: None.
- Return Values: None.
- Edge Cases: Adding an address that is already an administrator has no effect.

removeTournamentAdmin (Public)
- Description: Removes an address from the list of authorized administrators.
- Caller: Only addresses marked as administrators in the isAdmin mapping.
- Revert Conditions:
  - Reverts with "Only admin" if the caller is not an administrator.
- State Changes:
  - Sets the isAdmin mapping for the removed admin address to false.
- Events: None.
- Return Values: None.
- Edge Cases: Removing an address that is not an administrator has no effect. Removing the last administrator may leave the contract without any direct administrators, but signature-based access may still work if adminSigner is set.

setAdminSigner (Public)
- Description: Updates the address of the authorized signer for administrative actions.
- Caller: Only addresses marked as administrators in the isAdmin mapping.
- Revert Conditions:
  - Reverts with "Only admin" if the caller is not an administrator.
- State Changes:
  - Sets the adminSigner variable to the new address.
- Events: None.
- Return Values: None.
- Edge Cases: Setting the adminSigner to the zero address will cause all non-admin signature-based calls to revert with "Invalid signature".

4. Math Details
- No explicit mathematical operations are performed in this contract beyond those inherited from the SwissTournament base contract.
- The match resolver is expected to return a player ID (uint64) that is non-zero.
- No fees, rounding, or decimal handling are involved in this contract.

5. Interactions with Other Contracts
- The contract interacts with an external contract specified by the matchResolver address. This contract must implement the IMatchResolver interface, specifically the matchup function, which takes two player IDs (uint64) and returns the ID of the winning player (uint64).
- The contract uses the built-in ecrecover function to verify ECDSA signatures for non-administrative callers of playNextMatch.
- The contract inherits from the SwissTournament base contract, which manages the core tournament logic, including player advancement and match scheduling.