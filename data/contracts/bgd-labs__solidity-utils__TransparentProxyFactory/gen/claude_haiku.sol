pragma solidity >=0.8.0;
import {IOwnable} from './interfaces/IOwnable.sol';
import {ITransparentProxyFactory} from './interfaces/ITransparentProxyFactory.sol';
import {TransparentUpgradeableProxy} from './TransparentUpgradeableProxy.sol';
import {ProxyAdmin} from './ProxyAdmin.sol';

contract TransparentProxyFactory is ITransparentProxyFactory {
    function create(address logic, address admin, bytes calldata data) external returns (address) {
        TransparentUpgradeableProxy proxy = new TransparentUpgradeableProxy(logic, admin, data);
        emit ProxyCreated(address(proxy), logic, admin);
        return address(proxy);
    }

    function createProxyAdmin(address adminOwner) external returns (address) {
        ProxyAdmin proxyAdmin = new ProxyAdmin();
        IOwnable(address(proxyAdmin)).transferOwnership(adminOwner);
        emit ProxyAdminCreated(address(proxyAdmin), adminOwner);
        return address(proxyAdmin);
    }

    function createDeterministic(
        address logic,
        address admin,
        bytes calldata data,
        bytes32 salt
    ) external returns (address) {
        TransparentUpgradeableProxy proxy =
            new TransparentUpgradeableProxy{salt: salt}(logic, admin, data);
        emit ProxyDeterministicCreated(address(proxy), logic, admin, salt);
        return address(proxy);
    }

    function createDeterministicProxyAdmin(address adminOwner, bytes32 salt) external returns (address) {
        ProxyAdmin proxyAdmin = new ProxyAdmin{salt: salt}();
        IOwnable(address(proxyAdmin)).transferOwnership(adminOwner);
        emit ProxyAdminDeterministicCreated(address(proxyAdmin), adminOwner, salt);
        return address(proxyAdmin);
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
        bytes32 initCodeHash = keccak256(type(ProxyAdmin).creationCode);
        return _predictAddress(salt, initCodeHash);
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
