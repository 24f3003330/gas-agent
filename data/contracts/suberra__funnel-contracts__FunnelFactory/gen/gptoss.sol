// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import { IFunnelFactory } from "./interfaces/IFunnelFactory.sol";
import { IERC5827 } from "./interfaces/IERC5827.sol";
import { IERC5827Proxy } from "./interfaces/IERC5827Proxy.sol";
import { Funnel } from "./Funnel.sol";
import { Clones } from "openzeppelin-contracts/proxy/Clones.sol";

contract FunnelFactory is IFunnelFactory {
    using Clones for address;

    /// @notice Address of the Funnel implementation contract used for cloning.
    address public funnelImplementation;

    /// @notice Mapping from token address to its deployed Funnel contract.
    mapping(address => address) public deployments;

    /**
     * @dev Sets the implementation address for future clones.
     * @param _funnelImplementation Address of the Funnel implementation contract.
     */
    constructor(address _funnelImplementation) {
        funnelImplementation = _funnelImplementation;
    }

    /**
     * @inheritdoc IFunnelFactory
     */
    function deployFunnelForToken(address _tokenAddress) public returns (address _funnelAddress) {
        // Ensure the token address points to a contract (has code) and is not zero.
        if (_tokenAddress == address(0) || _tokenAddress.code.length == 0) {
            revert InvalidToken(_tokenAddress);
        }

        // Ensure we haven't already deployed a funnel for this token.
        if (deployments[_tokenAddress] != address(0)) {
            revert FunnelAlreadyDeployed(_tokenAddress);
        }

        // Deterministic salt derived from the token address.
        bytes32 salt = bytes32(uint256(uint160(_tokenAddress)));

        // Deploy the minimal proxy clone.
        address clone = funnelImplementation.cloneDeterministic(salt);

        // Initialise the clone with the token address.
        Funnel(clone).initialize(_tokenAddress);

        // Register the deployment.
        deployments[_tokenAddress] = clone;

        emit DeployedFunnel(_tokenAddress, clone);

        return clone;
    }

    /**
     * @inheritdoc IFunnelFactory
     */
    function getFunnelForToken(address _tokenAddress) public view returns (address _funnelAddress) {
        address funnel = deployments[_tokenAddress];
        if (funnel == address(0)) {
            revert FunnelNotDeployed(_tokenAddress);
        }
        return funnel;
    }

    /**
     * @inheritdoc IFunnelFactory
     */
    function isFunnel(address _funnelAddress) public view returns (bool) {
        // Quick check: address must be a contract.
        if (_funnelAddress == address(0) || _funnelAddress.code.length == 0) {
            return false;
        }

        // Try to read the base token via the proxy interface.
        try IERC5827Proxy(_funnelAddress).baseToken() returns (address token) {
            if (token == address(0)) {
                return false;
            }
            // Verify that the factory's registry maps this token to the queried address.
            return deployments[token] == _funnelAddress;
        } catch {
            return false;
        }
    }
}
