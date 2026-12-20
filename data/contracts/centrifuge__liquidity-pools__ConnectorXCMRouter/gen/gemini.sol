pragma solidity ^0.7.6;
pragma abicoder v2;

import {TypedMemView} from "memview-sol/TypedMemView.sol";
import {ConnectorMessages} from "../../Messages.sol";

interface ConnectorLike {
    function addPool(uint64 poolId) external;
    function addTranche(
        uint64 poolId,
        bytes16 trancheId,
        string calldata tokenName,
        string calldata tokenSymbol
    ) external;
    function updateMember(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 validUntil
    ) external;
    function updateTokenPrice(
        uint64 poolId,
        bytes16 trancheId,
        uint256 price
    ) external;
}

contract ConnectorXCMRouter {
    using TypedMemView for bytes;
    using TypedMemView for bytes29;
    using ConnectorMessages for bytes29;

    ConnectorLike public immutable connector;
    address public immutable centrifugeChainOrigin;

    modifier onlyCentrifugeChainOrigin() {
        require(msg.sender == centrifugeChainOrigin, "ConnectorXCMRouter/invalid-origin");
        _;
    }

    constructor(address connector_, address centrifugeChainOrigin_) {
        connector = ConnectorLike(connector_);
        centrifugeChainOrigin = centrifugeChainOrigin_;
    }

    function handle(bytes memory _message) external onlyCentrifugeChainOrigin {
        bytes29 view_ = _message.ref(0);

        if (view_.isAddPool()) {
            uint64 poolId = view_.parseAddPool();
            connector.addPool(poolId);
        } else if (view_.isAddTranche()) {
            (
                uint64 poolId,
                bytes16 trancheId,
                string memory tokenName,
                string memory tokenSymbol
            ) = view_.parseAddTranche();
            connector.addTranche(poolId, trancheId, tokenName, tokenSymbol);
        } else if (view_.isUpdateMember()) {
            (
                uint64 poolId,
                bytes16 trancheId,
                address user,
                uint256 validUntil
            ) = view_.parseUpdateMember();
            connector.updateMember(poolId, trancheId, user, validUntil);
        } else if (view_.isUpdateTokenPrice()) {
            (
                uint64 poolId,
                bytes16 trancheId,
                uint256 price
            ) = view_.parseUpdateTokenPrice();
            connector.updateTokenPrice(poolId, trancheId, price);
        } else {
            revert("invalid-message");
        }
    }
}
