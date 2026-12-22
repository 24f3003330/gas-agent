pragma solidity ^0.8.15;

import "openzeppelin-contracts/contracts/utils/Context.sol";
import "openzeppelin-contracts/contracts/access/Ownable.sol";
import "src/interfaces/IProofOfHumanityProxy.sol";
import "src/interfaces/IStarkNetMessaging.sol";

/// @title ProofOfHumanityStarkNetBridge
/// @notice Lets accounts registered on Proof of Humanity (L1) register their identity on StarkNet (L2).
contract ProofOfHumanityStarkNetBridge is Context, Ownable {
    /// @dev Proof of Humanity proxy used to check L1 registration.
    IProofOfHumanityProxy private immutable _pohProxy;

    /// @dev StarkNet messaging contract used to send L1 -> L2 messages.
    IStarkNetMessaging private immutable _starkNetMessaging;

    /// @dev Address of the Proof of Humanity registry contract on L2.
    uint256 private _l2ProofOfHumanityRegistryContract;

    /// @dev Selector of the registration function on the L2 registry.
    uint256 private _registerSelector;

    /// @notice Emitted when an L2 registration message is sent.
    event L2RegistrationTriggered(
        address indexed _submissionID,
        uint256 _l2RecipientAddress,
        uint256 _timestamp
    );

    /// @notice The account is not registered on L1 Proof of Humanity.
    error NotRegistered(address submissionID);

    /// @notice The L2 parameters have not been configured yet.
    error L2ParametersNotSet();

    /// @dev Reverts unless both L2 parameters are non-zero.
    modifier onlyIfL2ParametersSet() {
        if (_l2ProofOfHumanityRegistryContract == 0 || _registerSelector == 0) {
            revert L2ParametersNotSet();
        }
        _;
    }

    /// @param pohProxy_ Address of the Proof of Humanity proxy contract.
    /// @param starkNetMessaging_ Address of the StarkNet messaging contract.
    constructor(address pohProxy_, address starkNetMessaging_) {
        _pohProxy = IProofOfHumanityProxy(pohProxy_);
        _starkNetMessaging = IStarkNetMessaging(starkNetMessaging_);
    }

    /// @notice Sets the L2 registry address and registration selector. Can only be done once.
    /// @param l2ProofOfHumanityRegistryContract_ Address of the L2 registry contract.
    /// @param registerSelector_ Selector of the L2 registration function.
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

    /// @notice Registers the caller on L2, provided they are registered on L1.
    /// @param l2RecipientAddress Address on L2 to associate with the caller's submission.
    function registerToL2(uint256 l2RecipientAddress) public onlyIfL2ParametersSet {
        address sender = _msgSender();
        if (!_pohProxy.isRegistered(sender)) {
            revert NotRegistered(sender);
        }

        uint256[] memory payload = new uint256[](3);
        payload[0] = uint256(uint160(sender));
        payload[1] = l2RecipientAddress;
        payload[2] = block.timestamp;

        emit L2RegistrationTriggered(sender, l2RecipientAddress, block.timestamp);

        _starkNetMessaging.sendMessageToL2(
            _l2ProofOfHumanityRegistryContract,
            _registerSelector,
            payload
        );
    }
}
