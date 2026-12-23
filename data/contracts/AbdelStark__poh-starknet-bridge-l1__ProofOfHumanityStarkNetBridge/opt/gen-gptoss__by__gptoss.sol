// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import "openzeppelin-contracts/contracts/utils/Context.sol";
import "openzeppelin-contracts/contracts/access/Ownable.sol";
import "src/interfaces/IProofOfHumanityProxy.sol";
import "src/interfaces/IStarkNetMessaging.sol";

contract ProofOfHumanityStarkNetBridge is Context, Ownable {
    /* -------------------------------------------------------------------------- */
    /*                                   Events                                   */
    /* -------------------------------------------------------------------------- */
    event L2RegistrationTriggered(
        address indexed _submissionID,
        uint256 _l2RecipientAddress,
        uint256 _timestamp
    );

    /* -------------------------------------------------------------------------- */
    /*                                   Errors                                   */
    /* -------------------------------------------------------------------------- */
    error NotRegistered(address submissionID);
    error L2ParametersNotSet();

    /* -------------------------------------------------------------------------- */
    /*                               State Variables                              */
    /* -------------------------------------------------------------------------- */
    IProofOfHumanityProxy private immutable pohProxy;
    IStarkNetMessaging private immutable starkNetMessaging;

    // L2 parameters – kept private to avoid automatic getter generation
    uint256 private l2ProofOfHumanityRegistryContract;
    uint256 private registerSelector;

    /* -------------------------------------------------------------------------- */
    /*                                 Modifiers                                   */
    /* -------------------------------------------------------------------------- */
    modifier onlyIfL2ParametersSet() {
        if (l2ProofOfHumanityRegistryContract == 0 || registerSelector == 0) {
            revert L2ParametersNotSet();
        }
        _;
    }

    /* -------------------------------------------------------------------------- */
    /*                               Constructor                                   */
    /* -------------------------------------------------------------------------- */
    constructor(address pohProxy_, address starkNetMessaging_) {
        pohProxy = IProofOfHumanityProxy(pohProxy_);
        starkNetMessaging = IStarkNetMessaging(starkNetMessaging_);
    }

    /* -------------------------------------------------------------------------- */
    /*                         Configuration Functions                             */
    /* -------------------------------------------------------------------------- */
    function configureL2Parameters(
        uint256 l2ProofOfHumanityRegistryContract_,
        uint256 registerSelector_
    ) external onlyOwner {
        if (l2ProofOfHumanityRegistryContract != 0 || registerSelector != 0) {
            revert(
                "ProofOfHumanityStarkNetBridge: L2 parameters can be set only once"
            );
        }
        l2ProofOfHumanityRegistryContract = l2ProofOfHumanityRegistryContract_;
        registerSelector = registerSelector_;
    }

    /* -------------------------------------------------------------------------- */
    /*                           Bridge Functionality                               */
    /* -------------------------------------------------------------------------- */
    function registerToL2(uint256 l2RecipientAddress)
        external
        onlyIfL2ParametersSet
    {
        address sender = _msgSender();

        // Verify L1 registration
        if (!pohProxy.isRegistered(sender)) {
            revert NotRegistered(sender);
        }

        // Build payload: [sender address, L2 recipient, timestamp]
        uint256[] memory payload = new uint256[](3);
        payload[0] = uint256(uint160(sender));
        payload[1] = l2RecipientAddress;
        payload[2] = block.timestamp;

        // Send message to L2
        starkNetMessaging.sendMessageToL2(
            l2ProofOfHumanityRegistryContract,
            registerSelector,
            payload
        );

        // Emit event
        emit L2RegistrationTriggered(sender, l2RecipientAddress, block.timestamp);
    }
}
