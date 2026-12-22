pragma solidity >=0.8.0;

import {IOwnable} from './interfaces/IOwnable.sol';
import {ITransparentProxyFactory} from './interfaces/ITransparentProxyFactory.sol';
import {TransparentUpgradeableProxy} from './TransparentUpgradeableProxy.sol';
import {ProxyAdmin} from './ProxyAdmin.sol';

contract TransparentProxyFactory is ITransparentProxyFactory {
    event ProxyCreated(address proxy, address logic, address admin);
    event ProxyAdminCreated(address proxyAdmin, address adminOwner);
    event ProxyDeterministicCreated(
        address proxy,
        address logic,
        address admin,
        bytes32 salt
    );
    event ProxyAdminDeterministicCreated(
        address proxyAdmin,
        address adminOwner,
        bytes32 salt
    );

    function create(
        address logic,
        address admin,
        bytes calldata data
    ) external returns (address) {
        address proxy = address(new TransparentUpgradeableProxy(logic, admin, data));
        emit ProxyCreated(proxy, logic, admin);
        return proxy;
    }

    function createProxyAdmin(address adminOwner) external returns (address) {
        ProxyAdmin proxyAdmin = new ProxyAdmin();
        IOwnable(address(proxyAdmin)).transferOwnership(adminOwner);
        address deployed = address(proxyAdmin);
        emit ProxyAdminCreated(deployed, adminOwner);
        return deployed;
    }

    function createDeterministic(
        address logic,
        address admin,
        bytes calldata data,
        bytes32 salt
    ) external returns (address) {
        address proxy = address(
            new TransparentUpgradeableProxy{salt: salt}(logic, admin, data)
        );
        emit ProxyDeterministicCreated(proxy, logic, admin, salt);
        return proxy;
    }

    function createDeterministicProxyAdmin(
        address adminOwner,
        bytes32 salt
    ) external returns (address) {
        ProxyAdmin proxyAdmin = new ProxyAdmin{salt: salt}();
        IOwnable(address(proxyAdmin)).transferOwnership(adminOwner);
        address deployed = address(proxyAdmin);
        emit ProxyAdminDeterministicCreated(deployed, adminOwner, salt);
        return deployed;
    }

    function predictCreateDeterministic(
        address logic,
        address admin,
        bytes calldata data,
        bytes32 salt
    ) public view returns (address) {
        bytes32 initCodeHash = keccak256(
            abi.encodePacked(
                type(TransparentUpgradeableProxy).creationCode,
                abi.encode(logic, admin, data)
            )
        );
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), address(this), salt, initCodeHash)
                    )
                )
            )
        );
    }

    function predictCreateDeterministicProxyAdmin(
        bytes32 salt
    ) public view returns (address) {
        bytes32 initCodeHash = keccak256(type(ProxyAdmin).creationCode);
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), address(this), salt, initCodeHash)
                    )
                )
            )
        );
    }
}
