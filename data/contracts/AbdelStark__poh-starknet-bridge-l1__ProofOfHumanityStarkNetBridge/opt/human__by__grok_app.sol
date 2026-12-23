// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import "openzeppelin-contracts/contracts/utils/Context.sol";
import "openzeppelin-contracts/contracts/access/Ownable.sol";
import "src/interfaces/IProofOfHumanityProxy.sol";
import "src/interfaces/IStarkNetMessaging.sol";

contract ProofOfHumanityStarkNetBridge is Context, Ownable {
    /// EVENTS

    /** @dev Emitted when the registration to L2 has been triggered.
     *  @param _submissionID The ID of the submission.
     *  @param _l2RecipientAddress The recipient address on L2.
     *  @param _timestamp The timestamp when the L2 registration has been triggered.
     */
    event L2RegistrationTriggered(
        address indexed _submissionID,
        uint256 _l2RecipientAddress,
        uint256 _timestamp
    );

    /// ERRORS

    /** @dev Thrown when the address of the sender is not registered on proof of humanity protocol.
     *  @param submissionID The ID of the submission.
     */
    error NotRegistered(address submissionID);
    /** @dev Thrown when the L2 parameters are not set.
     */
    error L2ParametersNotSet();

    /// STORAGE

    // Address of ProofOfHumanity proxy contract
    IProofOfHumanityProxy private immutable _pohProxy;
    // Address of StarkNetMessaging contract
    IStarkNetMessaging private immutable _starkNetMessaging;
    // Address of ProofOfHumanity registry contract on L2
    uint256 private _l2ProofOfHumanityRegistryContract;
    // Selector of register function
    uint256 private _registerSelector;

    /** @dev Constructor.
     *  @param pohProxy_ The address of the ProofOfHumanity proxy contract.
     *  @param starkNetMessaging_ The address of the StarkNetMessaging contract.
     */
    constructor(address pohProxy_, address starkNetMessaging_) {
        _pohProxy = IProofOfHumanityProxy(pohProxy_);
        _starkNetMessaging = IStarkNetMessaging(starkNetMessaging_);
    }

    /** @dev Configure L2 specific parameters.
     *  @param l2ProofOfHumanityRegistryContract_ The address of ProofOfHumanity registry contract on L2.
     *  @param registerSelector_ The selector of register function.
     */
    function configureL2Parameters(
        uint256 l2ProofOfHumanityRegistryContract_,
        uint256 registerSelector_
    ) public onlyOwner {
        require(
            _l2ProofOfHumanityRegistryContract == 0 && _registerSelector == 0,
            "ProofOfHumanityStarkNetBridge: L2 parameters can be set only once"
        );
        _l2ProofOfHumanityRegistryContract = l2ProofOfHumanityRegistryContract_;
        _registerSelector = registerSelector_;
    }

    /** @dev Register the submission on L2 if it is registered on L1.
     *  @param l2RecipientAddress The L2 address to associate the registration with.
     */
    function registerToL2(uint256 l2RecipientAddress) public {
        // Cache storage so each slot is loaded once. Short-circuit order matches
        // the previous modifier: a zero registry skips the selector read.
        uint256 l2ProofOfHumanityRegistryContract = _l2ProofOfHumanityRegistryContract;
        if (l2ProofOfHumanityRegistryContract == 0) revert L2ParametersNotSet();
        uint256 registerSelector = _registerSelector;
        if (registerSelector == 0) revert L2ParametersNotSet();

        address sender = _msgSender();
        if (!_pohProxy.isRegistered(sender)) {
            revert NotRegistered({submissionID: sender});
        }

        uint256 registrationTimestamp = block.timestamp;
        uint256 senderAsUint = uint256(uint160(sender));

        // Length-prefixed uint256[3], identical layout to `new uint256[](3)`,
        // without zero-initialization or per-index bounds checks.
        uint256[] memory payload;
        assembly ("memory-safe") {
            payload := mload(0x40)
            mstore(0x40, add(payload, 0x80))
            mstore(payload, 3)
            mstore(add(payload, 0x20), senderAsUint)
            mstore(add(payload, 0x40), l2RecipientAddress)
            mstore(add(payload, 0x60), registrationTimestamp)
        }

        _starkNetMessaging.sendMessageToL2(
            l2ProofOfHumanityRegistryContract,
            registerSelector,
            payload
        );

        emit L2RegistrationTriggered(
            sender,
            l2RecipientAddress,
            registrationTimestamp
        );
    }
}
