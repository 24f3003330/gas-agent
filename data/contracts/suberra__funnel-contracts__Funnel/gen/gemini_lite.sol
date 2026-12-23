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
    using Address for address;
    using Strings for uint256;

    struct RenewableAllowance { 
        uint256 maxAmount; 
        uint256 remaining; 
        uint192 recoveryRate; 
        uint64 lastUpdated; 
    }

    address private _baseToken;
    uint256 public INITIAL_CHAIN_ID;
    bytes32 public INITIAL_DOMAIN_SEPARATOR;

    mapping(address => mapping(address => RenewableAllowance)) private rAllowance;
    mapping(address => uint256) private _nonces;

    bytes32 private constant PERMIT_TYPEHASH = keccak256(
        "Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"
    );

    bytes32 private constant PERMIT_RENEWABLE_TYPEHASH = keccak256(
        "PermitRenewable(address owner,address spender,uint256 value,uint256 recoveryRate,uint256 nonce,uint256 deadline)"
    );

    error RecoveryRateExceeded(uint256 recoveryRate, uint256 value);
    error InsufficientRenewableAllowance(uint256 available);

    event Approval(address indexed owner, address indexed spender, uint256 value);
    event RenewableApproval(address indexed owner, address indexed spender, uint256 value, uint256 recoveryRate);

    function initialize(address _token) public initializer {
        _baseToken = _token;
        INITIAL_CHAIN_ID = block.chainid;
        INITIAL_DOMAIN_SEPARATOR = _computeDomainSeparator();
    }

    function name() public view returns (string memory) {
        string memory tokenName;
        try IERC20Metadata(_baseToken).name() returns (string memory n) {
            tokenName = n;
        } catch {
            tokenName = "";
        }

        if (bytes(tokenName).length == 0) {
            tokenName = uint256(uint160(_baseToken)).toHexString(20);
        }

        return string(abi.encodePacked(tokenName, " (funnel)"));
    }

    function DOMAIN_SEPARATOR() public view override returns (bytes32) {
        if (block.chainid == INITIAL_CHAIN_ID) {
            return INITIAL_DOMAIN_SEPARATOR;
        }
        return _computeDomainSeparator();
    }

    function _computeDomainSeparator() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name())),
                keccak256(bytes("1")),
                block.chainid,
                address(this)
            )
        );
    }

    function _approve(address owner, address spender, uint256 value, uint256 recoveryRate) internal {
        if (recoveryRate > value) {
            revert RecoveryRateExceeded(recoveryRate, value);
        }

        rAllowance[owner][spender] = RenewableAllowance({
            maxAmount: value,
            remaining: value,
            recoveryRate: uint192(recoveryRate),
            lastUpdated: uint64(block.timestamp)
        });

        emit Approval(owner, spender, value);
        emit RenewableApproval(owner, spender, value, recoveryRate);
    }

    function approve(address _spender, uint256 _value) public override returns (bool success) {
        address owner = _msgData().length >= 24 ? _msgSender() : msg.sender;
        _approve(owner, _spender, _value, 0);
        return true;
    }

    function approveRenewable(address _spender, uint256 _value, uint256 _recoveryRate) public returns (bool success) {
        address owner = _msgSender();
        _approve(owner, _spender, _value, _recoveryRate);
        return true;
    }

    function _remainingAllowance(address _owner, address _spender) internal view returns (uint256) {
        RenewableAllowance memory allowanceData = rAllowance[_owner][_spender];
        if (allowanceData.maxAmount == type(uint256).max) {
            return type(uint256).max;
        }

        uint256 timeElapsed = block.timestamp > allowanceData.lastUpdated ? block.timestamp - allowanceData.lastUpdated : 0;
        uint256 recovered = timeElapsed * allowanceData.recoveryRate;
        uint256 total = allowanceData.remaining + recovered;

        return total > allowanceData.maxAmount ? allowanceData.maxAmount : total;
    }

    function allowance(address _owner, address _spender) public view returns (uint256 remaining) {
        return _remainingAllowance(_owner, _spender);
    }

    function renewableAllowance(address _owner, address _spender) public view returns (uint256 amount, uint256 recoveryRate) {
        RenewableAllowance memory data = rAllowance[_owner][_spender];
        return (data.maxAmount, data.recoveryRate);
    }

    function _verifySig(
        address owner,
        bytes32 structHash,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) internal view {
        bytes32 digest = keccak256(
            abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash)
        );

        if (owner.isContract()) {
            bytes memory signature = abi.encodePacked(r, s, v);
            if (IERC1271(owner).isValidSignature(digest, signature) != IERC1271.isValidSignature.selector) {
                revert("INVALID_SIGNATURE");
            }
        } else {
            address recovered = ecrecover(digest, v, r, s);
            if (recovered == address(0) || recovered != owner) {
                revert("INVALID_SIGNATURE");
            }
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
        if (block.timestamp > deadline) {
            revert("PERMIT_DEADLINE_EXPIRED");
        }

        bytes32 structHash = keccak256(
            abi.encode(
                PERMIT_TYPEHASH,
                owner,
                spender,
                value,
                _nonces[owner]++,
                deadline
            )
        );

        _verifySig(owner, structHash, v, r, s);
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
        if (block.timestamp > deadline) {
            revert("PERMIT_DEADLINE_EXPIRED");
        }

        bytes32 structHash = keccak256(
            abi.encode(
                PERMIT_RENEWABLE_TYPEHASH,
                owner,
                spender,
                value,
                recoveryRate,
                _nonces[owner]++,
                deadline
            )
        );

        _verifySig(owner, structHash, v, r, s);
        _approve(owner, spender, value, recoveryRate);
    }

    function transferFrom(address from, address to, uint256 amount) public returns (bool) {
        address spender = _msgSender();
        
        if (from != spender) {
            uint256 currentAllowance = _remainingAllowance(from, spender);
            if (currentAllowance < amount) {
                revert InsufficientRenewableAllowance({ available: currentAllowance });
            }

            if (currentAllowance != type(uint256).max) {
                RenewableAllowance storage allowanceData = rAllowance[from][spender];
                uint256 timeElapsed = block.timestamp > allowanceData.lastUpdated ? block.timestamp - allowanceData.lastUpdated : 0;
                uint256 recovered = timeElapsed * allowanceData.recoveryRate;
                uint256 total = allowanceData.remaining + recovered;
                if (total > allowanceData.maxAmount) {
                    total = allowanceData.maxAmount;
                }

                allowanceData.remaining = total - amount;
                allowanceData.lastUpdated = uint64(block.timestamp);
            }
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

        if (!to.isContract()) {
            revert("IERC5827Payable: transfer to non contract address");
        }

        try IERC1363Receiver(to).onTransferReceived(_msgSender(), from, value, data) returns (bytes4 retval) {
            if (retval != IERC1363Receiver.onTransferReceived.selector) {
                revert("IERC5827Payable: IERC1363Receiver returned wrong data");
            }
        } catch (bytes memory reason) {
            if (reason.length == 0) {
                revert("IERC5827Payable: transfer to non IERC1363Receiver implementer");
            } else {
                assembly {
                    revert(add(reason, 32), mload(reason))
                }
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

        if (!_spender.isContract()) {
            revert("IERC5827Payable: approve a non contract address");
        }

        try IERC5827Spender(_spender).onRenewableApprovalReceived(owner, _value, _recoveryRate, data) returns (bytes4 retval) {
            if (retval != IERC5827Spender.onRenewableApprovalReceived.selector) {
                revert("IERC5827Payable: IERC5827Spender returned wrong data");
            }
        } catch (bytes memory reason) {
            if (reason.length == 0) {
                revert("IERC5827Payable: approve a non IERC5827Spender implementer");
            } else {
                assembly {
                    revert(add(reason, 32), mload(reason))
                }
            }
        }

        return true;
    }

    function baseToken() external view returns (address) {
        return _baseToken;
    }

    function supportsInterface(bytes4 interfaceId) public view virtual returns (bool) {
        return
            interfaceId == type(IERC5827).interfaceId ||
            interfaceId == type(IERC5827Payable).interfaceId ||
            interfaceId == type(IERC5827Proxy).interfaceId ||
            interfaceId == 0x01ffc9a7; // ERC165
    }

    function balanceOf(address account) external view returns (uint256) {
        return ERC20(_baseToken).balanceOf(account);
    }

    function totalSupply() external view returns (uint256) {
        return ERC20(_baseToken).totalSupply();
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        address owner = _msgSender();
        ERC20(_baseToken).safeTransferFrom(owner, to, amount);
        return true;
    }

    fallback() external {
        address token = _baseToken;
        assembly {
            calldatacopy(0, 0, calldatasize())
            let result := staticcall(gas(), token, 0, calldatasize(), 0, 0)
            returndatacopy(0, 0, returndatasize())
            if iszero(result) {
                revert(0, returndatasize())
            }
            return(0, returndatasize())
        }
    }
}
