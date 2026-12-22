pragma solidity >=0.8.0;

import {IOwnable} from './interfaces/IOwnable.sol';
import {ITransparentProxyFactory} from './interfaces/ITransparentProxyFactory.sol';
import {TransparentUpgradeableProxy} from './TransparentUpgradeableProxy.sol';
import {ProxyAdmin} from './ProxyAdmin.sol';

/**
 * @title TransparentProxyFactory
 * @notice Stateless factory for TransparentUpgradeableProxy and ProxyAdmin contracts,
 * supporting both regular (CREATE) and deterministic (CREATE2) deployments.
 */
contract TransparentProxyFactory is ITransparentProxyFactory {
  /// @notice Deploys a new transparent proxy.
  function create(
    address logic,
    address admin,
    bytes calldata data
  ) external returns (address proxy) {
    proxy = address(new TransparentUpgradeableProxy(logic, admin, data));

    emit ProxyCreated(proxy, logic, admin);
  }

  /// @notice Deploys a new ProxyAdmin and transfers its ownership to `adminOwner`.
  function createProxyAdmin(address adminOwner) external returns (address proxyAdmin) {
    proxyAdmin = address(new ProxyAdmin());
    IOwnable(proxyAdmin).transferOwnership(adminOwner);

    emit ProxyAdminCreated(proxyAdmin, adminOwner);
  }

  /// @notice Deploys a new transparent proxy at an address determined by `salt` and the constructor arguments.
  function createDeterministic(
    address logic,
    address admin,
    bytes calldata data,
    bytes32 salt
  ) external returns (address proxy) {
    proxy = address(new TransparentUpgradeableProxy{salt: salt}(logic, admin, data));

    emit ProxyDeterministicCreated(proxy, logic, admin, salt);
  }

  /// @notice Deploys a new ProxyAdmin at an address determined by `salt` and transfers its ownership to `adminOwner`.
  function createDeterministicProxyAdmin(
    address adminOwner,
    bytes32 salt
  ) external returns (address proxyAdmin) {
    proxyAdmin = address(new ProxyAdmin{salt: salt}());
    IOwnable(proxyAdmin).transferOwnership(adminOwner);

    emit ProxyAdminDeterministicCreated(proxyAdmin, adminOwner, salt);
  }

  /// @notice Returns the address `createDeterministic` would deploy to for the given arguments.
  function predictCreateDeterministic(
    address logic,
    address admin,
    bytes calldata data,
    bytes32 salt
  ) public view returns (address) {
    return
      _predictCreate2Address(
        abi.encodePacked(
          type(TransparentUpgradeableProxy).creationCode,
          abi.encode(logic, admin, data)
        ),
        salt
      );
  }

  /// @notice Returns the address `createDeterministicProxyAdmin` would deploy to for the given salt.
  function predictCreateDeterministicProxyAdmin(bytes32 salt) public view returns (address) {
    return _predictCreate2Address(type(ProxyAdmin).creationCode, salt);
  }

  /**
   * @dev Computes the CREATE2 address for a deployment made by this contract.
   * @param initCode creation code followed by the ABI-encoded constructor arguments
   * @param salt CREATE2 salt
   */
  function _predictCreate2Address(
    bytes memory initCode,
    bytes32 salt
  ) internal view returns (address predicted) {
    bytes32 initCodeHash = keccak256(initCode);

    // Hashes 0xff ++ address(this) ++ salt ++ initCodeHash (85 bytes) using
    // unallocated memory past the free memory pointer, which is left unchanged.
    assembly {
      let ptr := mload(0x40)
      mstore(ptr, address())
      mstore(add(ptr, 0x20), salt)
      mstore(add(ptr, 0x40), initCodeHash)
      let start := add(ptr, 0x0b)
      mstore8(start, 0xff)
      predicted := and(keccak256(start, 85), 0xffffffffffffffffffffffffffffffffffffffff)
    }
  }
}
