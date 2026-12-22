pragma solidity >=0.8.0;
import {IOwnable} from './interfaces/IOwnable.sol';
import {ITransparentProxyFactory} from './interfaces/ITransparentProxyFactory.sol';
import {TransparentUpgradeableProxy} from './TransparentUpgradeableProxy.sol';
import {ProxyAdmin} from './ProxyAdmin.sol';

contract TransparentProxyFactory is ITransparentProxyFactory {
    bytes32 private immutable _proxyAdminInitCodeHash = keccak256(type(ProxyAdmin).creationCode);

    function create(address logic, address admin, bytes calldata data) external returns (address) {
        address proxy = address(new TransparentUpgradeableProxy(logic, admin, data));
        emit ProxyCreated(proxy, logic, admin);
        return proxy;
    }

    function createProxyAdmin(address adminOwner) external returns (address) {
        address proxyAdmin = address(new ProxyAdmin());
        IOwnable(proxyAdmin).transferOwnership(adminOwner);
        emit ProxyAdminCreated(proxyAdmin, adminOwner);
        return proxyAdmin;
    }

    function createDeterministic(
        address logic,
        address admin,
        bytes calldata data,
        bytes32 salt
    ) external returns (address) {
        address proxy = address(new TransparentUpgradeableProxy{salt: salt}(logic, admin, data));
        emit ProxyDeterministicCreated(proxy, logic, admin, salt);
        return proxy;
    }

    function createDeterministicProxyAdmin(address adminOwner, bytes32 salt) external returns (address) {
        address proxyAdmin = address(new ProxyAdmin{salt: salt}());
        IOwnable(proxyAdmin).transferOwnership(adminOwner);
        emit ProxyAdminDeterministicCreated(proxyAdmin, adminOwner, salt);
        return proxyAdmin;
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
        return _predictAddress(salt, initCodeHash);
    }

    function predictCreateDeterministicProxyAdmin(bytes32 salt) public view returns (address) {
        return _predictAddress(salt, _proxyAdminInitCodeHash);
    }

    function _predictAddress(bytes32 salt, bytes32 initCodeHash) private view returns (address) {
        return address(
            uint160(
                uint256(
                    keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, initCodeHash))
                )
            )
        );
    }
}
