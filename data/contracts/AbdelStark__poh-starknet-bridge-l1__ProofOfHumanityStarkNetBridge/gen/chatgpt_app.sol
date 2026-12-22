pragma solidity ^0.8.15;

import "openzeppelin-contracts/contracts/utils/Context.sol";
import "openzeppelin-contracts/contracts/access/Ownable.sol";
import "src/interfaces/IProofOfHumanityProxy.sol";
import "src/interfaces/IStarkNetMessaging.sol";

contract ProofOfHumanityStarkNetBridge is Context, Ownable {
    event L2RegistrationTriggered(
        address indexed _submissionID,
        uint256 _l2RecipientAddress,
        uint256 _timestamp
    );

    error NotRegistered(address submissionID);
    error L2ParametersNotSet();

    IProofOfHumanityProxy public pohProxy;
    IStarkNetMessaging public starkNetMessaging;
    uint256 public l2ProofOfHumanityRegistryContract;
    uint256 public registerSelector;

    constructor(address pohProxy_, address starkNetMessaging_) {
        pohProxy = IProofOfHumanityProxy(pohProxy_);
        starkNetMessaging = IStarkNetMessaging(starkNetMessaging_);
    }

    modifier onlyIfL2ParametersSet() {
        if (
            l2ProofOfHumanityRegistryContract == 0 ||
            registerSelector == 0
        ) {
            revert L2ParametersNotSet();
        }
        _;
    }

    function configureL2Parameters(
        uint256 l2ProofOfHumanityRegistryContract_,
        uint256 registerSelector_
    ) public onlyOwner {
        require(
            l2ProofOfHumanityRegistryContract == 0 && registerSelector == 0,
            "ProofOfHumanityStarkNetBridge: L2 parameters can be set only once"
        );

        l2ProofOfHumanityRegistryContract = l2ProofOfHumanityRegistryContract_;
        registerSelector = registerSelector_;
    }

    function registerToL2(uint256 l2RecipientAddress)
        public
        onlyIfL2ParametersSet
    {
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

        emit L2RegistrationTriggered(
            submissionID,
            l2RecipientAddress,
            timestamp
        );
    }
}
