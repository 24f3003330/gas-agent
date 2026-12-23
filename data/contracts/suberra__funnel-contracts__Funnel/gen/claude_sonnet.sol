pragma solidity ^0.8.15;

import { ERC20 } from "solmate/tokens/ERC20.sol";
import { SafeTransferLib } from "solmate/utils/SafeTransferLib.sol";
import { IERC20Metadata } from "openzeppelin-contracts/interfaces/IERC20Metadata.sol";
import { Address } from "openzeppelin-contracts/utils/Address.sol";
import { IERC1363Receiver } from "openzeppelin-contracts/interfaces/IERC1363Receiver.sol";
import { IERC1271 } from "openzeppelin-contracts/interfaces/IERC1271.sol";
import { Strings } from "openzeppelin-contracts/utils/Strings.sol";
import { Initializable } from "openzeppelin-contracts/proxy/utils/Initializable.sol";
import { IFunnel } from "./interfaces/IFunnel.sol";
import { IERC5827 } from "./interfaces/IERC5827.sol";
import { IERC5827Proxy } from "./interfaces/IERC5827Proxy.sol";
import { IERC5827Spender } from "./interfaces/IERC5827Spender.sol";
import { IERC5827Payable } from "./interfaces/IERC5827Payable.sol";
import { MetaTxContext } from "./lib/MetaTxContext.sol";
import { Nonces } from "./lib/Nonces.sol";
import { EIP712 } from "./lib/EIP712.sol";
import { NativeMetaTransaction } from "./lib/NativeMetaTransaction.sol";

contract Funnel is IFunnel, NativeMetaTransaction, MetaTxContext, Initializable {
    using SafeTransferLib for ERC20;

    struct RenewableAllowance {
        uint256 maxAmount;
        uint256 remaining;
        uint192 recoveryRate;
        uint64 lastUpdated;
    }

    bytes32 private constant _PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 private constant _PERMIT_RENEWABLE_TYPEHASH = keccak256(
        "PermitRenewable(address owner,address spender,uint256 value,uint256 recoveryRate,uint256 nonce,uint256 deadline)"
    );
    bytes32 private constant _DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    address private _baseToken;

    mapping(address => mapping(address => RenewableAllowance)) public rAllowance;

    uint256 internal INITIAL_CHAIN_ID;
    bytes32 internal INITIAL_DOMAIN_SEPARATOR;

    function initialize(address _token) public initializer {
        _baseToken = _token;
        INITIAL_CHAIN_ID = block.chainid;
        INITIAL_DOMAIN_SEPARATOR = _computeDomainSeparator();
    }

    function name() public view returns (string memory) {
        try IERC20Metadata(_baseToken).name() returns (string memory baseName) {
            if (bytes(baseName).length > 0) {
                return string.concat(baseName, " (funnel)");
            }
        } catch {}
        return string.concat(Strings.toHexString(uint256(uint160(_baseToken)), 20), " (funnel)");
    }

    function DOMAIN_SEPARATOR() public view override returns (bytes32) {
        return block.chainid == INITIAL_CHAIN_ID ? INITIAL_DOMAIN_SEPARATOR : _computeDomainSeparator();
    }

    function _computeDomainSeparator() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                _DOMAIN_TYPEHASH,
                keccak256(bytes(name())),
                keccak256("1"),
                block.chainid,
                address(this)
            )
        );
    }

    function _checkSignature(address signer, bytes32 structHash, uint8 v, bytes32 r, bytes32 s) private view {
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        if (signer.code.length > 0) {
            (bool ok, bytes memory ret) = signer.staticcall(
                abi.encodeWithSelector(IERC1271.isValidSignature.selector, digest, abi.encodePacked(r, s, v))
            );
            require(
                ok && ret.length >= 32 && abi.decode(ret, (bytes4)) == IERC1271.isValidSignature.selector,
                "INVALID_SIGNER"
            );
        } else {
            address recovered = ecrecover(digest, v, r, s);
            require(recovered != address(0) && recovered == signer, "INVALID_SIGNER");
        }
    }

    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) public virtual {
        require(deadline >= block.timestamp, "PERMIT_DEADLINE_EXPIRED");
        bytes32 structHash = keccak256(
            abi.encode(_PERMIT_TYPEHASH, owner, spender, value, nonces[owner]++, deadline)
        );
        _checkSignature(owner, structHash, v, r, s);
        _approve(owner, spender, value, 0);
    }

    function permitRenewable(
        address owner,
        address spender,
        uint256 value,
        uint256 recoveryRate,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) public virtual {
        require(deadline >= block.timestamp, "PERMIT_DEADLINE_EXPIRED");
        bytes32 structHash = keccak256(
            abi.encode(_PERMIT_RENEWABLE_TYPEHASH, owner, spender, value, recoveryRate, nonces[owner]++, deadline)
        );
        _checkSignature(owner, structHash, v, r, s);
        _approve(owner, spender, value, recoveryRate);
    }

    function approve(address _spender, uint256 _value) public override returns (bool success) {
        _approve(_msgSender(), _spender, _value, 0);
        return true;
    }

    function approveRenewable(address _spender, uint256 _value, uint256 _recoveryRate)
        public
        returns (bool success)
    {
        _approve(_msgSender(), _spender, _value, _recoveryRate);
        return true;
    }

    function _approve(address owner, address spender, uint256 value, uint256 recoveryRate) internal {
        if (recoveryRate > value) {
            revert RecoveryRateExceeded();
        }
        RenewableAllowance storage a = rAllowance[owner][spender];
        a.maxAmount = value;
        a.remaining = value;
        a.recoveryRate = uint192(recoveryRate);
        a.lastUpdated = uint64(block.timestamp);
        emit Approval(owner, spender, value);
        emit RenewableApproval(owner, spender, value, recoveryRate);
    }

    function _remainingAllowance(address _owner, address _spender) private view returns (uint256) {
        RenewableAllowance storage a = rAllowance[_owner][_spender];
        uint256 maxAmount = a.maxAmount;
        uint256 remaining = a.remaining;
        if (remaining >= maxAmount) {
            return maxAmount;
        }
        uint256 recovered = uint256(a.recoveryRate) * (block.timestamp - uint256(a.lastUpdated));
        if (recovered >= maxAmount - remaining) {
            return maxAmount;
        }
        return remaining + recovered;
    }

    function allowance(address _owner, address _spender) public view returns (uint256 remaining) {
        return _remainingAllowance(_owner, _spender);
    }

    function renewableAllowance(address _owner, address _spender)
        public
        view
        returns (uint256 amount, uint256 recoveryRate)
    {
        RenewableAllowance storage a = rAllowance[_owner][_spender];
        return (a.maxAmount, a.recoveryRate);
    }

    function transferFrom(address from, address to, uint256 amount) public returns (bool) {
        address spender = _msgSender();
        uint256 current = _remainingAllowance(from, spender);
        if (current < amount) {
            revert InsufficientRenewableAllowance({ available: current });
        }
        if (current != type(uint256).max) {
            RenewableAllowance storage a = rAllowance[from][spender];
            a.remaining = current - amount;
            a.lastUpdated = uint64(block.timestamp);
        }
        ERC20(_baseToken).safeTransferFrom(from, to, amount);
        return true;
    }

    function transferFromAndCall(address from, address to, uint256 value, bytes memory data)
        external
        returns (bool)
    {
        transferFrom(from, to, value);
        require(to.code.length > 0, "IERC5827Payable: transfer to non contract address");
        try IERC1363Receiver(to).onTransferReceived(_msgSender(), from, value, data) returns (bytes4 retval) {
            require(
                retval == IERC1363Receiver.onTransferReceived.selector,
                "IERC5827Payable: IERC1363Receiver returned wrong data"
            );
        } catch (bytes memory reason) {
            if (reason.length == 0) {
                revert("IERC5827Payable: transfer to non IERC1363Receiver implementer");
            }
            assembly {
                revert(add(32, reason), mload(reason))
            }
        }
        return true;
    }

    function approveRenewableAndCall(
        address _spender,
        uint256 _value,
        uint256 _recoveryRate,
        bytes calldata data
    ) external returns (bool) {
        address owner = _msgSender();
        _approve(owner, _spender, _value, _recoveryRate);
        require(_spender.code.length > 0, "IERC5827Payable: approve a non contract address");
        try IERC5827Spender(_spender).onRenewableApprovalReceived(owner, _value, _recoveryRate, data) returns (
            bytes4 retval
        ) {
            require(
                retval == IERC5827Spender.onRenewableApprovalReceived.selector,
                "IERC5827Payable: IERC5827Spender returned wrong data"
            );
        } catch (bytes memory reason) {
            if (reason.length == 0) {
                revert("IERC5827Payable: approve a non IERC5827Spender implementer");
            }
            assembly {
                revert(add(32, reason), mload(reason))
            }
        }
        return true;
    }

    function baseToken() external view returns (address) {
        return _baseToken;
    }

    function supportsInterface(bytes4 interfaceId) public view virtual returns (bool) {
        return interfaceId == type(IERC5827).interfaceId
            || interfaceId == type(IERC5827Payable).interfaceId
            || interfaceId == type(IERC5827Proxy).interfaceId;
    }

    function balanceOf(address account) external view returns (uint256) {
        return ERC20(_baseToken).balanceOf(account);
    }

    function totalSupply() external view returns (uint256) {
        return ERC20(_baseToken).totalSupply();
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        ERC20(_baseToken).safeTransferFrom(_msgSender(), to, amount);
        return true;
    }

    fallback() external {
        address token = _baseToken;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let ok := staticcall(gas(), token, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch ok
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }
}
