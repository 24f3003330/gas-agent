pragma solidity ^0.7.6;
pragma abicoder v2;

import {TypedMemView} from "memview-sol/TypedMemView.sol";
import {ConnectorMessages} from "../../Messages.sol";

interface ConnectorLike {
    function addPool(uint64 poolId) external;

    function addTranche(
        uint64 poolId,
        bytes16 trancheId,
        string memory tokenName,
        string memory tokenSymbol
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
    address private immutable centrifugeChainOrigin;

    constructor(address connector_, address centrifugeChainOrigin_) {
        connector = ConnectorLike(connector_);
        centrifugeChainOrigin = centrifugeChainOrigin_;
    }

    modifier onlyCentrifugeChainOrigin() {
        require(
            msg.sender == centrifugeChainOrigin,
            "ConnectorXCMRouter/invalid-origin"
        );
        _;
    }

    function handle(bytes memory _message)
        external
        onlyCentrifugeChainOrigin
    {
        bytes29 message = _message.ref(0);

        if (message.isAddPool()) {
            connector.addPool(message.parseAddPool());
            return;
        }

        if (message.isAddTranche()) {
            (
                uint64 poolId,
                bytes16 trancheId,
                string memory tokenName,
                string memory tokenSymbol
            ) = message.parseAddTranche();

            connector.addTranche(
                poolId,
                trancheId,
                tokenName,
                tokenSymbol
            );
            return;
        }

        if (message.isUpdateMember()) {
            (
                uint64 poolId,
                bytes16 trancheId,
                address user,
                uint256 amount
            ) = message.parseUpdateMember();

            connector.updateMember(
                poolId,
                trancheId,
                user,
                amount
            );
            return;
        }

        if (message.isUpdateTokenPrice()) {
            (
                uint64 poolId,
                bytes16 trancheId,
                uint256 price
            ) = message.parseUpdateTokenPrice();

            connector.updateTokenPrice(
                poolId,
                trancheId,
                price
            );
            return;
        }

        revert("invalid-message");
    }
}

// Optimization: early-return dispatch and elimination of a temporary variable.
// Original validation, parsing and external call ordering are retained.
// Compilation, behavioral equivalence and gas savings have not been benchmarked.
