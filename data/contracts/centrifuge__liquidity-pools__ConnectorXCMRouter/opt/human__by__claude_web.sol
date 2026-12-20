// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.7.6;
pragma abicoder v2;

import {TypedMemView} from "memview-sol/TypedMemView.sol";
import {ConnectorMessages} from "../../Messages.sol";

interface ConnectorLike {
    function addPool(uint64 poolId) external;
    function addTranche(uint64 poolId, bytes16 trancheId, string memory tokenName, string memory tokenSymbol) external;
    function updateMember(uint64 poolId, bytes16 trancheId, address user, uint256 validUntil) external;
    function updateTokenPrice(uint64 poolId, bytes16 trancheId, uint256 price) external;
}

contract ConnectorXCMRouter {
    using TypedMemView for bytes;
    using TypedMemView for bytes29;
    using ConnectorMessages for bytes29;

    ConnectorLike public immutable connector;

    // Immutable because the origin is assigned only during construction.
    address immutable centrifugeChainOrigin;

    constructor(address connector_, address centrifugeChainOrigin_) {
        connector = ConnectorLike(connector_);
        centrifugeChainOrigin = centrifugeChainOrigin_;
    }

    modifier onlyCentrifugeChainOrigin() {
        require(msg.sender == centrifugeChainOrigin, "ConnectorXCMRouter/invalid-origin");
        _;
    }

    function handle(
        bytes memory _message
    ) external onlyCentrifugeChainOrigin {
        bytes29 _msg = _message.ref(0);

        if (ConnectorMessages.isAddPool(_msg)) {
            uint64 poolId = ConnectorMessages.parseAddPool(_msg);
            connector.addPool(poolId);
            return;
        }

        if (ConnectorMessages.isAddTranche(_msg)) {
            (
                uint64 poolId,
                bytes16 trancheId,
                string memory tokenName,
                string memory tokenSymbol
            ) = ConnectorMessages.parseAddTranche(_msg);

            connector.addTranche(poolId, trancheId, tokenName, tokenSymbol);
            return;
        }

        if (ConnectorMessages.isUpdateMember(_msg)) {
            (
                uint64 poolId,
                bytes16 trancheId,
                address user,
                uint256 amount
            ) = ConnectorMessages.parseUpdateMember(_msg);

            connector.updateMember(poolId, trancheId, user, amount);
            return;
        }

        if (ConnectorMessages.isUpdateTokenPrice(_msg)) {
            (
                uint64 poolId,
                bytes16 trancheId,
                uint256 price
            ) = ConnectorMessages.parseUpdateTokenPrice(_msg);

            connector.updateTokenPrice(poolId, trancheId, price);
            return;
        }

        revert("invalid-message");
    }
}

// Verification note: Compilation, gas benchmarks and the existing test
// suite have not been executed. Making the origin immutable changes
// the internal storage layout but preserves its use in this contract.
