pragma solidity >=0.8.0;

import {IOwnable} from './interfaces/IOwnable.sol';
import {ITransparentProxyFactory} from './interfaces/ITransparentProxyFactory.sol';
import {TransparentUpgradeableProxy} from './TransparentUpgradeableProxy.sol';
import {ProxyAdmin} from './ProxyAdmin.sol';

contract TransparentProxyFactory is ITransparentProxyFactory {
    /* --------------------------------------------------------------------- */
    /* Events                                                               */
    /* --------------------------------------------------------------------- */
    event ProxyCreated(address indexed proxy, address indexed logic, address indexed admin);
    event ProxyAdminCreated(address indexed proxyAdmin, address indexed adminOwner);
    event ProxyDeterministicCreated(address indexed proxy, address indexed logic, address indexed admin, bytes32 salt);
    event ProxyAdminDeterministicCreated(address indexed proxyAdmin, address indexed adminOwner, bytes32 salt);

    /* --------------------------------------------------------------------- */
    /* Proxy creation (non‑deterministic)                                    */
    /* --------------------------------------------------------------------- */
    function create(
        address logic,
        address admin,
        bytes calldata data
    ) external returns (address proxy) {
        proxy = address(new TransparentUpgradeableProxy(logic, admin, data));
        emit ProxyCreated(proxy, logic, admin);
    }

    function createProxyAdmin(address adminOwner) external returns (address proxyAdmin) {
        ProxyAdmin admin = new ProxyAdmin();
        // Transfer ownership to the desired owner
        IOwnable(address(admin)).transferOwnership(adminOwner);
        proxyAdmin = address(admin);
        emit ProxyAdminCreated(proxyAdmin, adminOwner);
    }

    /* --------------------------------------------------------------------- */
    /* Proxy creation (deterministic)                                        */
    /* --------------------------------------------------------------------- */
    function createDeterministic(
        address logic,
        address admin,
        bytes calldata data,
        bytes32 salt
    ) external returns (address proxy) {
        proxy = address(new TransparentUpgradeableProxy{salt: salt}(logic, admin, data));
        emit ProxyDeterministicCreated(proxy, logic, admin, salt);
    }

    function createDeterministicProxyAdmin(
        address adminOwner,
        bytes32 salt
    ) external returns (address proxyAdmin) {
        ProxyAdmin admin = new ProxyAdmin{salt: salt}();
        IOwnable(address(admin)).transferOwnership(adminOwner);
        proxyAdmin = address(admin);
        emit ProxyAdminDeterministicCreated(proxyAdmin, adminOwner, salt);
    }

    /* --------------------------------------------------------------------- */
    /* Prediction helpers                                                   */
    /* --------------------------------------------------------------------- */
    function predictCreateDeterministic(
        address logic,
        address admin,
        bytes calldata data,
        bytes32 salt
    ) public view returns (address predicted) {
        bytes memory creationCode = type(TransparentUpgradeableProxy).creationCode;
        bytes memory constructorArgs = abi.encode(logic, admin, data);
        bytes32 hash = keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(abi.encodePacked(creationCode, constructorArgs))));
        predicted = address(uint160(uint256(hash)));
    }

    function predictCreateDeterministicProxyAdmin(
        bytes32 salt
    ) public view returns (address predicted) {
        bytes memory creationCode = type(ProxyAdmin).creationCode;
        bytes32 hash = keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(creationCode)));
        predicted = address(uint160(uint256(hash)));
    }
}
