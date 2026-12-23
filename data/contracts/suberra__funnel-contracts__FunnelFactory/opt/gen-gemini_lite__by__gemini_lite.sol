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
        if (deployments[_tokenAddress] != address(0)) {
            revert FunnelAlreadyDeployed();
        }
        if (_tokenAddress.code.length == 0) {
            revert InvalidToken();
        }

        _funnelAddress = _deployFunnel(_tokenAddress);
        deployments[_tokenAddress] = _funnelAddress;

        emit DeployedFunnel(_tokenAddress, _funnelAddress);
    }

    function getFunnelForToken(address _tokenAddress) public view returns (address _funnelAddress) {
        _funnelAddress = deployments[_tokenAddress];
        if (_funnelAddress == address(0)) {
            revert FunnelNotDeployed();
        }
    }

    function isFunnel(address _funnelAddress) public view returns (bool) {
        if (_funnelAddress.code.length == 0) {
            return false;
        }

        try IERC5827Proxy(_funnelAddress).baseToken() returns (address token) {
            if (token == address(0)) {
                return false;
            }
            if (deployments[token] != _funnelAddress) {
                return false;
            }
            return true;
        } catch {
            return false;
        }
    }

    function _deployFunnel(address _tokenAddress) internal returns (address _funnelAddress) {
        bytes32 salt = bytes32(uint256(uint160(_tokenAddress)));
        _funnelAddress = funnelImplementation.cloneDeterministic(salt);
        Funnel(_funnelAddress).initialize(_tokenAddress);
    }
}
