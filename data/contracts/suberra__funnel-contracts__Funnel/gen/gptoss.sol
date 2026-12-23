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

    /* -------------------------------------------------------------------------- */
    /*                                   Events                                   */
    /* -------------------------------------------------------------------------- */
    event RenewableApproval(address indexed owner, address indexed spender, uint256 maxAmount, uint256 recoveryRate);

    /* -------------------------------------------------------------------------- */
    /*                                   Errors                                   */
    /* -------------------------------------------------------------------------- */
    error RecoveryRateExceeded();
    error InsufficientRenewableAllowance(uint256 available);
    error InvalidSignature();

    /* -------------------------------------------------------------------------- */
    /*                                 Structures                                 */
    /* -------------------------------------------------------------------------- */
    struct RenewableAllowance {
        uint256 maxAmount;
        uint256 remaining;
        uint192 recoveryRate;
        uint64 lastUpdated;
    }

    /* -------------------------------------------------------------------------- */
    /*                                 Storage                                    */
    /* -------------------------------------------------------------------------- */
    address private _baseToken;
    mapping(address => mapping(address => RenewableAllowance)) private rAllowance;
    mapping(address => uint256) public nonces;

    uint256 public INITIAL_CHAIN_ID;
    bytes32 public INITIAL_DOMAIN_SEPARATOR;

    /* -------------------------------------------------------------------------- */
    /*                               Constants                                    */
    /* -------------------------------------------------------------------------- */
    bytes32 private constant PERMIT_TYPEHASH = keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 private constant PERMIT_RENEWABLE_TYPEHASH = keccak256("PermitRenewable(address owner,address spender,uint256 value,uint256 recoveryRate,uint256 nonce,uint256 deadline)");

    /* -------------------------------------------------------------------------- */
    /*                               Initializer                                   */
    /* -------------------------------------------------------------------------- */
    function initialize(address _token) public initializer {
        _baseToken = _token;
        INITIAL_CHAIN_ID = block.chainid;
        INITIAL_DOMAIN_SEPARATOR = _buildDomainSeparator(_name());
    }

    /* -------------------------------------------------------------------------- */
    /*                               View Functions                               */
    /* -------------------------------------------------------------------------- */
    function name() public view returns (string memory) {
        // try to get name from underlying token
        try IERC20Metadata(_baseToken).name() returns (string memory tokenName) {
            if (bytes(tokenName).length != 0) {
                return string(abi.encodePacked(tokenName, " (funnel)"));
            }
        } catch {}
        // fallback to address hex
        return string(abi.encodePacked(Strings.toHexString(uint256(uint160(_baseToken))), " (funnel)"));
    }

    function DOMAIN_SEPARATOR() public view override returns (bytes32) {
        if (block.chainid == INITIAL_CHAIN_ID) {
            return INITIAL_DOMAIN_SEPARATOR;
        } else {
            return _buildDomainSeparator(_name());
        }
    }

    function allowance(address _owner, address _spender) public view returns (uint256) {
        RenewableAllowance storage a = rAllowance[_owner][_spender];
        if (a.maxAmount == type(uint256).max) {
            return type(uint256).max;
        }
        uint256 elapsed = block.timestamp - a.lastUpdated;
        uint256 recovered = a.recoveryRate * elapsed;
        uint256 effective = a.remaining + recovered;
        if (effective > a.maxAmount) effective = a.maxAmount;
        return effective;
    }

    function renewableAllowance(address _owner, address _spender) public view returns (uint256 amount, uint256 recoveryRate) {
        RenewableAllowance storage a = rAllowance[_owner][_spender];
        return (a.maxAmount, a.recoveryRate);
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

    /* -------------------------------------------------------------------------- */
    /*                               Internal Helpers                              */
    /* -------------------------------------------------------------------------- */
    function _name() internal view returns (string memory) {
        // internal helper to compute name without revert strings
        try IERC20Metadata(_baseToken).name() returns (string memory tokenName) {
            if (bytes(tokenName).length != 0) {
                return string(abi.encodePacked(tokenName, " (funnel)"));
            }
        } catch {}
        return string(abi.encodePacked(Strings.toHexString(uint256(uint160(_baseToken))), " (funnel)"));
    }

    function _buildDomainSeparator(string memory tokenName) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(tokenName)),
                keccak256(bytes("1")),
                block.chainid,
                address(this)
            )
        );
    }

    function _verifySignature(address signer, bytes32 digest, uint8 v, bytes32 r, bytes32 s) internal view {
        // Try EOA recovery first
        address recovered = ecrecover(digest, v, r, s);
        if (recovered == signer) {
            return;
        }
        // If signer is a contract, use ERC1271
        if (Address.isContract(signer)) {
            bytes4 result = IERC1271(signer).isValidSignature(digest, abi.encodePacked(r, s, v));
            if (result == IERC1271.isValidSignature.selector) {
                return;
            }
        }
        revert InvalidSignature();
    }

    function _approve(address owner, address spender, uint256 maxAmount, uint256 recoveryRate) internal {
        if (recoveryRate > maxAmount) revert RecoveryRateExceeded();
        RenewableAllowance storage a = rAllowance[owner][spender];
        a.maxAmount = maxAmount;
        a.remaining = maxAmount;
        a.recoveryRate = uint192(recoveryRate);
        a.lastUpdated = uint64(block.timestamp);
        emit Approval(owner, spender, maxAmount);
        emit RenewableApproval(owner, spender, maxAmount, recoveryRate);
    }

    function _spendAllowance(address owner, address spender, uint256 amount) internal {
        uint256 current = allowance(owner, spender);
        if (current < amount) revert InsufficientRenewableAllowance({available: current});
        if (current != type(uint256).max) {
            RenewableAllowance storage a = rAllowance[owner][spender];
            uint256 elapsed = block.timestamp - a.lastUpdated;
            uint256 recovered = a.recoveryRate * elapsed;
            uint256 effective = a.remaining + recovered;
            if (effective > a.maxAmount) effective = a.maxAmount;
            a.remaining = effective - amount;
            a.lastUpdated = uint64(block.timestamp);
        }
    }

    /* -------------------------------------------------------------------------- */
    /*                               Approval Functions                             */
    /* -------------------------------------------------------------------------- */
    function approve(address _spender, uint256 _value) public override returns (bool success) {
        _approve(msg.sender, _spender, _value, 0);
        return true;
    }

    function approveRenewable(address _spender, uint256 _value, uint256 _recoveryRate) public returns (bool success) {
        _approve(msg.sender, _spender, _value, _recoveryRate);
        return true;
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
        uint256 currentNonce = nonces[owner];
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, currentNonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        _verifySignature(owner, digest, v, r, s);
        nonces[owner] = currentNonce + 1;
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
        if (recoveryRate > value) revert RecoveryRateExceeded();
        uint256 currentNonce = nonces[owner];
        bytes32 structHash = keccak256(abi.encode(PERMIT_RENEWABLE_TYPEHASH, owner, spender, value, recoveryRate, currentNonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        _verifySignature(owner, digest, v, r, s);
        nonces[owner] = currentNonce + 1;
        _approve(owner, spender, value, recoveryRate);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Transfer Functions                             */
    /* -------------------------------------------------------------------------- */
    function transferFrom(address from, address to, uint256 amount) public returns (bool) {
        _spendAllowance(from, msg.sender, amount);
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
        if (!Address.isContract(to)) revert("IERC5827Payable: transfer to non contract address");
        bytes4 selector = IERC1363Receiver(to).onTransferReceived(msg.sender, from, value, data);
        require(selector == IERC1363Receiver.onTransferReceived.selector, "IERC5827Payable: IERC1363Receiver returned wrong data");
        return true;
    }

    function approveRenewableAndCall(
        address _spender,
        uint256 _value,
        uint256 _recoveryRate,
        bytes calldata data
    ) external returns (bool) {
        approveRenewable(_spender, _value, _recoveryRate);
        if (!Address.isContract(_spender)) revert("IERC5827Payable: approve a non contract address");
        bytes4 selector = IERC5827Spender(_spender).onRenewableApprovalReceived(msg.sender, _value, _recoveryRate, data);
        require(selector == IERC5827Spender.onRenewableApprovalReceived.selector, "IERC5827Payable: IERC5827Spender returned wrong data");
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        ERC20(_baseToken).safeTransferFrom(msg.sender, to, amount);
        return true;
    }

    /* -------------------------------------------------------------------------- */
    /*                                 Fallback                                    */
    /* -------------------------------------------------------------------------- */
    fallback() external {
        (bool success, bytes memory ret) = _baseToken.staticcall(msg.data);
        require(success, "Funnel: fallback call failed");
        assembly {
            return(add(ret, 32), mload(ret))
        }
    }
}
