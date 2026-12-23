pragma solidity ^0.8.15;

import { IFunnelFactory } from "./interfaces/IFunnelFactory.sol";
import { IERC5827 } from "./interfaces/IERC5827.sol";
import { IERC5827Proxy } from "./interfaces/IERC5827Proxy.sol";
import { Funnel } from "./Funnel.sol";
import { Clones } from "openzeppelin-contracts/proxy/Clones.sol";

contract FunnelFactory is IFunnelFactory {
    using Clones for address;

    address public funnelImplementation;
    mapping(address => address) public deployments;

    constructor(address _funnelImplementation) {
        funnelImplementation = _funnelImplementation;
    }

    function deployFunnelForToken(address _tokenAddress) public returns (address _funnelAddress) {
        mapping(address => address) storage deployedFunnels = deployments;
        if (deployedFunnels[_tokenAddress] != address(0)) revert FunnelAlreadyDeployed();
        if (_tokenAddress.code.length == 0) revert InvalidToken();

        _funnelAddress = funnelImplementation.cloneDeterministic(
            bytes32(uint256(uint160(_tokenAddress)))
        );
        Funnel(_funnelAddress).initialize(_tokenAddress);
        deployedFunnels[_tokenAddress] = _funnelAddress;

        emit DeployedFunnel(_tokenAddress, _funnelAddress);
    }

    function getFunnelForToken(address _tokenAddress) public view returns (address _funnelAddress) {
        _funnelAddress = deployments[_tokenAddress];
        if (_funnelAddress == address(0)) revert FunnelNotDeployed();
    }

    function isFunnel(address _funnelAddress) public view returns (bool) {
        if (_funnelAddress.code.length == 0) return false;

        try IERC5827Proxy(_funnelAddress).baseToken() returns (address tokenAddress) {
            if (tokenAddress == address(0)) return false;
            return deployments[tokenAddress] == _funnelAddress;
        } catch {
            return false;
        }
    }
}
