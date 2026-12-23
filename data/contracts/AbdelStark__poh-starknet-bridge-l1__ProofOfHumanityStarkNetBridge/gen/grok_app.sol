// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import "openzeppelin-contracts/contracts/utils/Context.sol";
import "openzeppelin-contracts/contracts/access/Ownable.sol";
import "src/interfaces/IProofOfHumanityProxy.sol";
import "src/interfaces/IStarkNetMessaging.sol";

/// @title ProofOfHumanityStarkNetBridge
/// @notice Bridges Proof of Humanity registrations from Ethereum (L1) to StarkNet (L2).
/// @dev Registration messages are sent only for submissions registered on the L1 proxy,
///      and only after the owner has configured the L2 registry address and selector.
contract ProofOfHumanityStarkNetBridge is Context, Ownable {
    event L2RegistrationTriggered(
        address indexed _submissionID,
        uint256 _l2RecipientAddress,
        uint256 _timestamp
    );

    error NotRegistered(address submissionID);
    error L2ParametersNotSet();

    IProofOfHumanityProxy public immutable pohProxy;
    IStarkNetMessaging public immutable starkNetMessaging;

    uint256 public l2ProofOfHumanityRegistryContract;
    uint256 public registerSelector;

    modifier onlyIfL2ParametersSet() {
        if (l2ProofOfHumanityRegistryContract == 0 || registerSelector == 0) {
            revert L2ParametersNotSet();
        }
        _;
    }

    /// @param pohProxy_ L1 Proof of Humanity proxy used to check registration.
    /// @param starkNetMessaging_ StarkNet messaging contract used to send L2 messages.
    constructor(address pohProxy_, address starkNetMessaging_) {
        pohProxy = IProofOfHumanityProxy(pohProxy_);
        starkNetMessaging = IStarkNetMessaging(starkNetMessaging_);
    }

    /// @notice Sets the L2 registry address and registration selector. Callable once, by the owner.
    /// @param l2ProofOfHumanityRegistryContract_ L2 Proof of Humanity registry contract address.
    /// @param registerSelector_ Selector of the L2 registration function.
    function configureL2Parameters(
        uint256 l2ProofOfHumanityRegistryContract_,
        uint256 registerSelector_
    ) public onlyOwner {
        if (l2ProofOfHumanityRegistryContract != 0 || registerSelector != 0) {
            revert("ProofOfHumanityStarkNetBridge: L2 parameters can be set only once");
        }
        l2ProofOfHumanityRegistryContract = l2ProofOfHumanityRegistryContract_;
        registerSelector = registerSelector_;
    }

    /// @notice Sends an L2 registration message for the caller if they are registered on L1.
    /// @param l2RecipientAddress Recipient identity address on StarkNet.
    function registerToL2(uint256 l2RecipientAddress) public onlyIfL2ParametersSet {
        address submissionID = _msgSender();
        if (!pohProxy.isRegistered(submissionID)) {
            revert NotRegistered(submissionID);
        }

        uint256 timestamp = block.timestamp;

        uint256[] memory payload = new uint256[](3);
        payload[0] = uint256(uint160(submissionID));
        payload[1] = l2RecipientAddress;
        payload[2] = timestamp;

        starkNetMessaging.sendMessageToL2(
            l2ProofOfHumanityRegistryContract,
            registerSelector,
            payload
        );

        emit L2RegistrationTriggered(submissionID, l2RecipientAddress, timestamp);
    }
}
