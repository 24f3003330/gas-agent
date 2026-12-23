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

    address private _baseToken;
    mapping(address => mapping(address => RenewableAllowance)) private rAllowance;
    mapping(address => uint256) private _nonces;
    uint256 private INITIAL_CHAIN_ID;
    bytes32 private INITIAL_DOMAIN_SEPARATOR;

    error RecoveryRateExceeded();
    error InsufficientRenewableAllowance(uint256 available);

    event RenewableApproval(address indexed owner, address indexed spender, uint256 value, uint256 recoveryRate);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function initialize(address _token) public initializer {
        _baseToken = _token;
        INITIAL_CHAIN_ID = block.chainid;
        INITIAL_DOMAIN_SEPARATOR = _domainSeparator(block.chainid);
    }

    function name() public view returns (string memory) {
        (bool ok, bytes memory data) = _baseToken.staticcall(abi.encodeWithSelector(IERC20Metadata.name.selector));
        string memory tokenName;
        if (ok) {
            try this.decodeName(data) returns (string memory n) {
                tokenName = n;
            } catch {}
        }
        if (bytes(tokenName).length == 0) tokenName = Strings.toHexString(uint160(_baseToken), 20);
        return string.concat(tokenName, " (funnel)");
    }

    function decodeName(bytes calldata data) external pure returns (string memory) {
        return abi.decode(data, (string));
    }

    function DOMAIN_SEPARATOR() public view override returns (bytes32) {
        return block.chainid == INITIAL_CHAIN_ID ? INITIAL_DOMAIN_SEPARATOR : _domainSeparator(block.chainid);
    }

    function _domainSeparator(uint256 chainId) private view returns (bytes32) {
        return keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256(bytes(name())),
            keccak256("1"),
            chainId,
            address(this)
        ));
    }

    function permit(address owner, address spender, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s) public virtual {
        require(block.timestamp <= deadline, "PERMIT_DEADLINE_EXPIRED");
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), keccak256(abi.encode(
            keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
            owner, spender, value, _nonces[owner]++, deadline
        ))));
        require(ecrecover(digest, v, r, s) == owner, "INVALID_SIGNATURE");
        _approve(owner, spender, value, 0);
    }

    function permitRenewable(address owner, address spender, uint256 value, uint256 recoveryRate, uint256 deadline, uint8 v, bytes32 r, bytes32 s) public virtual {
        require(block.timestamp <= deadline, "PERMIT_DEADLINE_EXPIRED");
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), keccak256(abi.encode(
            keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
            owner, spender, value, _nonces[owner]++, deadline
        ))));
        require(ecrecover(digest, v, r, s) == owner, "INVALID_SIGNATURE");
        _approve(owner, spender, value, recoveryRate);
    }

    function approve(address _spender, uint256 _value) public override returns (bool success) {
        _approve(_msgSender(), _spender, _value, 0);
        return true;
    }

    function approveRenewable(address _spender, uint256 _value, uint256 _recoveryRate) public returns (bool success) {
        _approve(_msgSender(), _spender, _value, _recoveryRate);
        return true;
    }

    function _approve(address owner, address spender, uint256 value, uint256 rate) private {
        if (rate > value) revert RecoveryRateExceeded();
        rAllowance[owner][spender] = RenewableAllowance(value, value, uint192(rate), uint64(block.timestamp));
        emit Approval(owner, spender, value);
        emit RenewableApproval(owner, spender, value, rate);
    }

    function allowance(address owner, address spender) public view returns (uint256 remaining) {
        RenewableAllowance storage a = rAllowance[owner][spender];
        uint256 recovered = uint256(a.recoveryRate) * (block.timestamp - a.lastUpdated);
        uint256 amount = a.remaining + recovered;
        return amount > a.maxAmount ? a.maxAmount : amount;
    }

    function renewableAllowance(address owner, address spender) public view returns (uint256 amount, uint256 recoveryRate) {
        RenewableAllowance storage a = rAllowance[owner][spender];
        return (a.maxAmount, a.recoveryRate);
    }

    function transferFrom(address from, address to, uint256 amount) public returns (bool) {
        address spender = _msgSender();
        uint256 available = allowance(from, spender);
        if (available < amount) revert InsufficientRenewableAllowance(available);
        if (available != type(uint256).max) {
            RenewableAllowance storage a = rAllowance[from][spender];
            a.remaining = available - amount;
            a.lastUpdated = uint64(block.timestamp);
        }
        ERC20(_baseToken).safeTransferFrom(from, to, amount);
        return true;
    }

    function transferFromAndCall(address from, address to, uint256 value, bytes memory data) external returns (bool) {
        transferFrom(from, to, value);
        require(Address.isContract(to), "IERC5827Payable: transfer to non contract address");
        bytes4 result = IERC1363Receiver(to).onTransferReceived(_msgSender(), from, value, data);
        require(result == IERC1363Receiver.onTransferReceived.selector, "IERC5827Payable: IERC1363Receiver returned wrong data");
        return true;
    }

    function approveRenewableAndCall(address spender, uint256 value, uint256 recoveryRate, bytes calldata data) external returns (bool) {
        _approve(_msgSender(), spender, value, recoveryRate);
        require(Address.isContract(spender), "IERC5827Payable: approve a non contract address");
        bytes4 result = IERC5827Spender(spender).onRenewableApprovalReceived(_msgSender(), value, recoveryRate, data);
        require(result == IERC5827Spender.onRenewableApprovalReceived.selector, "IERC5827Payable: IERC5827Spender returned wrong data");
        return true;
    }

    function baseToken() external view returns (address) { return _baseToken; }
    function supportsInterface(bytes4 id) public view virtual returns (bool) {
        return id == type(IERC5827).interfaceId || id == type(IERC5827Payable).interfaceId || id == type(IERC5827Proxy).interfaceId;
    }
    function balanceOf(address account) external view returns (uint256) { return IERC20Metadata(_baseToken).balanceOf(account); }
    function totalSupply() external view returns (uint256) { return IERC20Metadata(_baseToken).totalSupply(); }
    function transfer(address to, uint256 amount) external returns (bool) {
        ERC20(_baseToken).safeTransferFrom(_msgSender(), to, amount);
        return true;
    }

    fallback() external {
        (bool ok, bytes memory data) = _baseToken.staticcall(msg.data);
        if (!ok) assembly { revert(add(data, 32), mload(data)) }
        assembly { return(add(data, 32), mload(data)) }
    }
}
