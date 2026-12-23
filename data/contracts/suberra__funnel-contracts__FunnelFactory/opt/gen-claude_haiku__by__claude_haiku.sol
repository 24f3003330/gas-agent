pragma solidity ^0.8.15;
import { IFunnelFactory } from "./interfaces/IFunnelFactory.sol";
import { IERC5827 } from "./interfaces/IERC5827.sol";
import { IERC5827Proxy } from "./interfaces/IERC5827Proxy.sol";
import { Funnel } from "./Funnel.sol";
import { Clones } from "openzeppelin-contracts/proxy/Clones.sol";

/// @title FunnelFactory
/// @notice Deploys and tracks deterministic Funnel clones, one per ERC-20 token.
contract FunnelFactory is IFunnelFactory {
    using Clones for address;

    /// @notice Logic contract used as the blueprint for all Funnel clones.
    address public immutable funnelImplementation;

    /// @notice Registry mapping a token address to its deployed Funnel address.
    mapping(address => address) public deployments;

    /// @param _funnelImplementation Address of the Funnel logic contract.
    constructor(address _funnelImplementation) {
        funnelImplementation = _funnelImplementation;
    }

    /// @notice Deploys a Funnel for `_tokenAddress` if one does not already exist.
    /// @param _tokenAddress The ERC-20 token to wrap.
    /// @return _funnelAddress The address of the newly deployed Funnel.
    function deployFunnelForToken(address _tokenAddress) public returns (address _funnelAddress) {
        if (deployments[_tokenAddress] != address(0)) {
            revert FunnelAlreadyDeployed();
        }
        if (_tokenAddress.code.length == 0) {
            revert InvalidToken();
        }

        // Clone deterministically using the token address as salt, then initialize.
        _funnelAddress = funnelImplementation.cloneDeterministic(bytes32(uint256(uint160(_tokenAddress))));
        Funnel(_funnelAddress).initialize(_tokenAddress);

        deployments[_tokenAddress] = _funnelAddress;

        emit DeployedFunnel(_tokenAddress, _funnelAddress);
    }

    /// @notice Returns the Funnel associated with `_tokenAddress`.
    /// @param _tokenAddress The ERC-20 token to look up.
    /// @return _funnelAddress The Funnel address registered for the token.
    function getFunnelForToken(address _tokenAddress) public view returns (address _funnelAddress) {
        _funnelAddress = deployments[_tokenAddress];
        if (_funnelAddress == address(0)) {
            revert FunnelNotDeployed();
        }
    }

    /// @notice Checks whether `_funnelAddress` is a Funnel managed by this factory.
    /// @dev Returns false on any failure instead of reverting.
    /// @param _funnelAddress The address to verify.
    /// @return True if the address is the registered Funnel for its base token.
    function isFunnel(address _funnelAddress) public view returns (bool) {
        if (_funnelAddress.code.length == 0) {
            return false;
        }

        try IERC5827Proxy(_funnelAddress).baseToken() returns (address _baseToken) {
            // deployments[address(0)] is always zero (tokens must have code), and
            // _funnelAddress is non-zero here, so no separate zero check is needed.
            return deployments[_baseToken] == _funnelAddress;
        } catch {
            return false;
        }
    }
}
