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

    struct RenewableAllowance { uint256 maxAmount; uint256 remaining; uint192 recoveryRate; uint64 lastUpdated; }

    bytes32 internal constant FUNNEL_EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant FUNNEL_PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 internal constant FUNNEL_PERMIT_RENEWABLE_TYPEHASH =
        keccak256("PermitRenewable(address owner,address spender,uint256 value,uint256 recoveryRate,uint256 nonce,uint256 deadline)");
    bytes32 internal constant FUNNEL_VERSION_HASH = keccak256("1");
    bytes4 internal constant FUNNEL_ERC1271_MAGIC_VALUE = 0x1626ba7e;
    uint256 internal constant FUNNEL_SECP256K1_HALF_N =
        0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    address internal _baseToken;
    uint256 internal INITIAL_CHAIN_ID;
    bytes32 internal INITIAL_DOMAIN_SEPARATOR;
    mapping(address => mapping(address => RenewableAllowance)) internal rAllowance;

    function initialize(address _token) public initializer {
        _baseToken = _token;
        INITIAL_CHAIN_ID = block.chainid;
        INITIAL_DOMAIN_SEPARATOR = _computeDomainSeparator();
    }

    function name() public view returns (string memory) {
        (bool ok, bytes memory data) = _baseToken.staticcall(abi.encodeWithSignature("name()"));
        if (ok && data.length >= 64) {
            string memory tokenName = abi.decode(data, (string));
            if (bytes(tokenName).length != 0) {
                return string.concat(tokenName, " (funnel)");
            }
        }
        return string.concat(Strings.toHexString(uint256(uint160(_baseToken)), 20), " (funnel)");
    }

    function DOMAIN_SEPARATOR() public view override returns (bytes32) {
        if (block.chainid == INITIAL_CHAIN_ID) {
            return INITIAL_DOMAIN_SEPARATOR;
        }
        return _computeDomainSeparator();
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
        uint256 nonce = _consumeFunnelNonce(owner);
        bytes32 structHash = keccak256(
            abi.encode(FUNNEL_PERMIT_TYPEHASH, owner, spender, value, nonce, deadline)
        );
        _verifySig(owner, _hashTypedData(structHash), v, r, s);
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
        uint256 nonce = _consumeFunnelNonce(owner);
        bytes32 structHash = keccak256(
            abi.encode(FUNNEL_PERMIT_RENEWABLE_TYPEHASH, owner, spender, value, recoveryRate, nonce, deadline)
        );
        _verifySig(owner, _hashTypedData(structHash), v, r, s);
        _approve(owner, spender, value, recoveryRate);
    }

    function approve(address _spender, uint256 _value) public override returns (bool success) {
        _approve(msg.sender, _spender, _value, 0);
        return true;
    }

    function approveRenewable(
        address _spender,
        uint256 _value,
        uint256 _recoveryRate
    ) public returns (bool success) {
        _approve(msg.sender, _spender, _value, _recoveryRate);
        return true;
    }

    function allowance(address _owner, address _spender) public view returns (uint256 remaining) {
        return _remainingAllowance(_owner, _spender);
    }

    function renewableAllowance(
        address _owner,
        address _spender
    ) public view returns (uint256 amount, uint256 recoveryRate) {
        RenewableAllowance storage a = rAllowance[_owner][_spender];
        return (a.maxAmount, a.recoveryRate);
    }

    function transferFrom(address from, address to, uint256 amount) public returns (bool) {
        uint256 current = _remainingAllowance(from, msg.sender);
        if (current < amount) {
            revert InsufficientRenewableAllowance({ available: current });
        }
        if (current != type(uint256).max) {
            RenewableAllowance storage a = rAllowance[from][msg.sender];
            a.remaining = current - amount;
            a.lastUpdated = uint64(block.timestamp);
        }
        ERC20(_baseToken).safeTransferFrom(from, to, amount);
        return true;
    }

    function transferFromAndCall(
        address from,
        address to,
        uint256 value,
        bytes memory data
    ) external returns (bool) {
        transferFrom(from, to, value);
        require(Address.isContract(to), "IERC5827Payable: transfer to non contract address");
        _callReceiver(
            to,
            abi.encodeWithSelector(
                IERC1363Receiver.onTransferReceived.selector,
                msg.sender,
                from,
                value,
                data
            ),
            IERC1363Receiver.onTransferReceived.selector,
            "IERC5827Payable: transfer to non IERC1363Receiver implementer",
            "IERC5827Payable: IERC1363Receiver returned wrong data"
        );
        return true;
    }

    function approveRenewableAndCall(
        address _spender,
        uint256 _value,
        uint256 _recoveryRate,
        bytes calldata data
    ) external returns (bool) {
        _approve(msg.sender, _spender, _value, _recoveryRate);
        require(Address.isContract(_spender), "IERC5827Payable: approve a non contract address");
        _callReceiver(
            _spender,
            abi.encodeWithSelector(
                IERC5827Spender.onRenewableApprovalReceived.selector,
                msg.sender,
                _value,
                _recoveryRate,
                data
            ),
            IERC5827Spender.onRenewableApprovalReceived.selector,
            "IERC5827Payable: approve a non IERC5827Spender implementer",
            "IERC5827Payable: IERC5827Spender returned wrong data"
        );
        return true;
    }

    function baseToken() external view returns (address) {
        return _baseToken;
    }

    function supportsInterface(bytes4 interfaceId) public view virtual returns (bool) {
        return
            interfaceId == type(IERC5827).interfaceId ||
            interfaceId == type(IERC5827Payable).interfaceId ||
            interfaceId == type(IERC5827Proxy).interfaceId;
    }

    function balanceOf(address account) external view returns (uint256) {
        return ERC20(_baseToken).balanceOf(account);
    }

    function totalSupply() external view returns (uint256) {
        return ERC20(_baseToken).totalSupply();
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        ERC20(_baseToken).safeTransferFrom(msg.sender, to, amount);
        return true;
    }

    fallback() external {
        address token = _baseToken;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let result := staticcall(gas(), token, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            switch result
            case 0 { revert(0, returndatasize()) }
            default { return(0, returndatasize()) }
        }
    }

    function _approve(
        address _owner,
        address _spender,
        uint256 _value,
        uint256 _recoveryRate
    ) internal {
        if (_recoveryRate > _value || _recoveryRate > type(uint192).max) {
            revert RecoveryRateExceeded();
        }
        rAllowance[_owner][_spender] = RenewableAllowance({
            maxAmount: _value,
            remaining: _value,
            recoveryRate: uint192(_recoveryRate),
            lastUpdated: uint64(block.timestamp)
        });
        emit Approval(_owner, _spender, _value);
        emit RenewableApproval(_owner, _spender, _value, _recoveryRate);
    }

    function _remainingAllowance(address _owner, address _spender) internal view returns (uint256) {
        RenewableAllowance storage a = rAllowance[_owner][_spender];
        uint256 cap = a.maxAmount;
        uint256 stored = a.remaining;
        if (stored >= cap) {
            return cap;
        }
        uint256 rate = a.recoveryRate;
        if (rate == 0) {
            return stored;
        }
        uint256 elapsed = block.timestamp - a.lastUpdated;
        uint256 headroom = cap - stored;
        // elapsed * rate > headroom  <=>  elapsed > headroom / rate (integer division)
        if (elapsed > headroom / rate) {
            return cap;
        }
        return stored + elapsed * rate;
    }

    function _consumeFunnelNonce(address owner) internal returns (uint256) {
        uint256 current = nonces[owner];
        nonces[owner] = current + 1;
        return current;
    }

    function _computeDomainSeparator() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                FUNNEL_EIP712_DOMAIN_TYPEHASH,
                keccak256(bytes(name())),
                FUNNEL_VERSION_HASH,
                block.chainid,
                address(this)
            )
        );
    }

    function _hashTypedData(bytes32 structHash) internal view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
    }

    function _verifySig(
        address owner,
        bytes32 digest,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) internal view {
        if (owner.code.length == 0) {
            require(uint256(s) <= FUNNEL_SECP256K1_HALF_N, "INVALID_SIGNATURE");
            address signer = ecrecover(digest, v, r, s);
            require(signer != address(0) && signer == owner, "INVALID_SIGNATURE");
        } else {
            bytes memory signature = abi.encodePacked(r, s, v);
            require(
                IERC1271(owner).isValidSignature(digest, signature) == FUNNEL_ERC1271_MAGIC_VALUE,
                "INVALID_SIGNATURE"
            );
        }
    }

    function _callReceiver(
        address target,
        bytes memory callData,
        bytes4 expected,
        string memory notImplementedMsg,
        string memory wrongDataMsg
    ) private {
        (bool success, bytes memory returndata) = target.call(callData);
        if (!success) {
            if (returndata.length == 0) {
                revert(notImplementedMsg);
            }
            assembly {
                revert(add(returndata, 32), mload(returndata))
            }
        }
        if (returndata.length < 32 || bytes4(returndata) != expected) {
            revert(wrongDataMsg);
        }
    }
}
