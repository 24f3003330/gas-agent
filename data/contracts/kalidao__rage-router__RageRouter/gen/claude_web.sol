// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.4;

import {ERC1155STF} from "./utils/ERC1155STF.sol";
import {TokenBurn} from "./utils/TokenBurn.sol";
import {TokenSupply} from "./utils/TokenSupply.sol";
import {mulDivDown} from "@solbase/src/utils/FixedPointMath.sol";
import {safeTransferFrom} from "@solbase/src/utils/SafeTransfer.sol";
import {SelfPermit} from "@solbase/src/utils/SelfPermit.sol";
import {Multicallable} from "@solbase/src/utils/Multicallable.sol";
import {ReentrancyGuard} from "@solbase/src/utils/ReentrancyGuard.sol";

/// @dev Token standard of a redemption token or of a withdrawn asset.
enum Standard {
    ERC20,
    ERC721,
    ERC1155
}

/// @dev Redemption configuration of a treasury for a given token and id.
/// `burner` is the recipient of redeemed tokens (zero address burns them).
/// A positive `trigger` is the redemption start time; a negative one is the
/// (negated) redemption deadline.
struct Redemption {
    address burner;
    int88 trigger;
    Standard std;
}

/// @dev An asset (and id, for ERC1155) to withdraw from the treasury.
struct Withdrawal {
    address asset;
    Standard std;
    uint256 id;
}

/// @title RageRouter
/// @notice Ragequit router: redeem a pro-rata share of a treasury's assets by
/// burning (or sending to a burner) a redemption token.
contract RageRouter is SelfPermit, Multicallable, ReentrancyGuard {
    /// -----------------------------------------------------------------------
    /// events
    /// -----------------------------------------------------------------------

    event RagequitSet(
        address indexed treasury,
        address indexed burner,
        address indexed token,
        Standard std,
        uint256 id,
        int88 trigger
    );

    event Ragequit(
        address indexed redeemer,
        address indexed treasury,
        address indexed token,
        uint256 id,
        Withdrawal[] withdrawals,
        uint256 quitAmount
    );

    /// -----------------------------------------------------------------------
    /// errors
    /// -----------------------------------------------------------------------

    error Triggered();

    error InvalidAssetOrder();

    error NotOwner();

    error InvalidSig();

    /// -----------------------------------------------------------------------
    /// EIP-712 storage
    /// -----------------------------------------------------------------------

    bytes32 internal constant SET_RAGEQUIT_TYPEHASH = keccak256(
        "SetRagequit(address treasury,address burner,address token,uint8 std,uint256 id,int88 trigger,uint256 nonce)"
    );

    bytes32 internal constant WITHDRAWAL_TYPEHASH =
        keccak256("Withdrawal(address asset,uint8 std,uint256 id)");

    bytes32 internal constant RAGEQUIT_TYPEHASH = keccak256(
        "Ragequit(address redeemer,address treasury,address token,uint256 id,Withdrawal[] withdrawals,uint256 quitAmount,uint256 nonce)Withdrawal(address asset,uint8 std,uint256 id)"
    );

    uint256 internal immutable INITIAL_CHAIN_ID;

    bytes32 internal immutable INITIAL_DOMAIN_SEPARATOR;

    /// -----------------------------------------------------------------------
    /// storage
    /// -----------------------------------------------------------------------

    mapping(address => mapping(address => mapping(uint256 => Redemption)))
        public redemptions;

    mapping(address => uint256) public nonces;

    /// -----------------------------------------------------------------------
    /// constructor
    /// -----------------------------------------------------------------------

    constructor() payable {
        INITIAL_CHAIN_ID = block.chainid;
        INITIAL_DOMAIN_SEPARATOR = _computeDomainSeparator();
    }

    /// -----------------------------------------------------------------------
    /// EIP-712
    /// -----------------------------------------------------------------------

    function DOMAIN_SEPARATOR() public view virtual returns (bytes32) {
        return block.chainid == INITIAL_CHAIN_ID
            ? INITIAL_DOMAIN_SEPARATOR
            : _computeDomainSeparator();
    }

    function _computeDomainSeparator() internal view virtual returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256("RageRouter"),
                keccak256("1"),
                block.chainid,
                address(this)
            )
        );
    }

    /// -----------------------------------------------------------------------
    /// setRagequit
    /// -----------------------------------------------------------------------

    /// @notice Configure a ragequit for the caller's treasury.
    function setRagequit(
        address burner,
        address token,
        Standard std,
        uint256 id,
        int88 trigger
    ) public payable virtual {
        redemptions[msg.sender][token][id] = Redemption(burner, trigger, std);

        emit RagequitSet(msg.sender, burner, token, std, id, trigger);
    }

    /// @notice Configure a ragequit for `treasury` with its EIP-712 signature.
    function setRagequit(
        address treasury,
        address burner,
        address token,
        Standard std,
        uint256 id,
        int88 trigger,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) public payable virtual nonReentrant {
        // the nonce is consumed while building the digest
        address signer = ecrecover(
            _setRagequitDigest(treasury, burner, token, std, id, trigger),
            v,
            r,
            s
        );

        if (signer != treasury || treasury == address(0)) revert InvalidSig();

        redemptions[treasury][token][id] = Redemption(burner, trigger, std);

        emit RagequitSet(treasury, burner, token, std, id, trigger);
    }

    function _setRagequitDigest(
        address treasury,
        address burner,
        address token,
        Standard std,
        uint256 id,
        int88 trigger
    ) internal virtual returns (bytes32) {
        uint256 nonce;
        unchecked {
            nonce = nonces[treasury]++;
        }

        return keccak256(
            abi.encodePacked(
                "\x19\x01",
                DOMAIN_SEPARATOR(),
                keccak256(
                    abi.encode(
                        SET_RAGEQUIT_TYPEHASH,
                        treasury,
                        burner,
                        token,
                        std,
                        id,
                        trigger,
                        nonce
                    )
                )
            )
        );
    }

    /// -----------------------------------------------------------------------
    /// ragequit
    /// -----------------------------------------------------------------------

    /// @notice Redeem a share of `treasury` for the caller.
    function ragequit(
        address treasury,
        address token,
        uint256 id,
        Withdrawal[] calldata withdrawals,
        uint256 quitAmount
    ) public payable virtual nonReentrant {
        _ragequit(msg.sender, treasury, token, id, withdrawals, quitAmount);
    }

    /// @notice Redeem a share of `treasury` for `redeemer` with its EIP-712
    /// signature.
    function ragequit(
        address redeemer,
        address treasury,
        address token,
        uint256 id,
        Withdrawal[] calldata withdrawals,
        uint256 quitAmount,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) public payable virtual nonReentrant {
        // the nonce is consumed while building the digest
        address signer = ecrecover(
            _ragequitDigest(
                redeemer, treasury, token, id, withdrawals, quitAmount
            ),
            v,
            r,
            s
        );

        if (signer != redeemer || redeemer == address(0)) revert InvalidSig();

        _ragequit(redeemer, treasury, token, id, withdrawals, quitAmount);
    }

    function _ragequitDigest(
        address redeemer,
        address treasury,
        address token,
        uint256 id,
        Withdrawal[] calldata withdrawals,
        uint256 quitAmount
    ) internal virtual returns (bytes32) {
        uint256 nonce;
        unchecked {
            nonce = nonces[redeemer]++;
        }

        bytes32 withdrawalsHash = _hashWithdrawals(withdrawals);

        return keccak256(
            abi.encodePacked(
                "\x19\x01",
                DOMAIN_SEPARATOR(),
                keccak256(
                    abi.encodePacked(
                        abi.encode(
                            RAGEQUIT_TYPEHASH, redeemer, treasury, token, id
                        ),
                        abi.encode(withdrawalsHash, quitAmount, nonce)
                    )
                )
            )
        );
    }

    function _hashWithdrawals(Withdrawal[] calldata withdrawals)
        internal
        pure
        virtual
        returns (bytes32)
    {
        uint256 length = withdrawals.length;
        bytes32[] memory hashes = new bytes32[](length);

        for (uint256 i; i < length;) {
            Withdrawal calldata w = withdrawals[i];
            hashes[i] =
                keccak256(abi.encode(WITHDRAWAL_TYPEHASH, w.asset, w.std, w.id));
            unchecked {
                ++i;
            }
        }

        return keccak256(abi.encodePacked(hashes));
    }

    /// -----------------------------------------------------------------------
    /// internal ragequit logic
    /// -----------------------------------------------------------------------

    function _ragequit(
        address redeemer,
        address treasury,
        address token,
        uint256 id,
        Withdrawal[] calldata withdrawals,
        uint256 quitAmount
    ) internal virtual {
        uint256 supply;

        (supply, quitAmount) =
            _redeemToken(redeemer, treasury, token, id, quitAmount);

        _withdraw(redeemer, treasury, withdrawals, quitAmount, supply);

        emit Ragequit(redeemer, treasury, token, id, withdrawals, quitAmount);
    }

    /// @dev Checks the trigger window, burns or forwards the redemption token
    /// and returns the supply to measure against and the amount of shares
    /// redeemed (1 for ERC721).
    function _redeemToken(
        address redeemer,
        address treasury,
        address token,
        uint256 id,
        uint256 quitAmount
    ) internal virtual returns (uint256 supply, uint256 amount) {
        Redemption memory red = redemptions[treasury][token][id];

        int88 trigger = red.trigger;

        if (trigger >= 0) {
            if (block.timestamp < uint256(uint88(trigger))) revert Triggered();
        } else {
            unchecked {
                if (block.timestamp > uint256(uint88(-trigger))) {
                    revert Triggered();
                }
            }
        }

        address burner = red.burner;
        amount = quitAmount;

        if (red.std == Standard.ERC20) {
            if (burner == address(0)) {
                supply = TokenSupply(token).totalSupply();
                TokenBurn(token).burnFrom(redeemer, quitAmount);
            } else {
                unchecked {
