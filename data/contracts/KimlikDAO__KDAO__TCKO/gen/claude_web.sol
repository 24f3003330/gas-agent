// SPDX-License-Identifier: MIT

pragma solidity 0.8.17;

import "./KilitliTCKO.sol";
import "interfaces/Addresses.sol";
import "interfaces/DistroStage.sol";
import "interfaces/IDAOKasasi.sol";
import "interfaces/IERC20Permit.sol";

/**
 * @title TCKO
 * @notice ERC20 token representing a share of the KimlikDAO treasury and
 * voting rights over treasury investment decisions.
 *
 * Balance slot layout (256 bits):
 *
 *   [255..232] tick0 (24 bits)
 *   [231..212] tick1 (20 bits)
 *   [211..192] tick2 (20 bits)
 *   [191..144] snapshot2 balance (48 bits)
 *   [143..96]  snapshot1 balance (48 bits)
 *   [95..48]   snapshot0 balance (48 bits)
 *   [47..0]    current unlocked balance (48 bits)
 *
 * The global `tick` variable uses the same positions for the tick markers.
 * An account's snapshot slot `i` is valid iff its tick marker equals the
 * global one; otherwise the account has not moved since the last snapshot
 * and the current balance is the snapshot balance.
 */
contract TCKO is IERC20Permit, HasDistroStage {
    mapping(address => mapping(address => uint256)) public override allowance;
    uint256 public override totalSupply;
    uint256 public totalMinted;

    mapping(address => uint256) private balances;
    address private presale2Contract;
    uint256 private tick;

    uint256 private constant MASK48 = (1 << 48) - 1;
    uint256 private constant TICK0_MASK = 0xFFFFFF << 232;
    uint256 private constant TICK1_MASK = 0xFFFFF << 212;
    uint256 private constant TICK2_MASK = 0xFFFFF << 192;
    uint256 private constant ALL_TICKS_MASK =
        TICK0_MASK | TICK1_MASK | TICK2_MASK;

    uint256 private constant UNIT = 1_000_000;
    uint256 private constant STAGE_CAP_UNIT = 20_000_000 * 1_000_000;

    // ---------------------------------------------------------------------
    // Token metadata
    // ---------------------------------------------------------------------

    function name() external pure override returns (string memory) {
        return "KimlikDAO Tokeni";
    }

    function symbol() external pure override returns (string memory) {
        return "TCKO";
    }

    function decimals() external pure override returns (uint8) {
        return 6;
    }

    function maxSupply() external pure returns (uint256) {
        return 100_000_000 * UNIT;
    }

    function circulatingSupply() external view returns (uint256) {
        return totalSupply - (balances[TCKOK] & MASK48);
    }

    function supplyCap() public view returns (uint256) {
        uint256 stage = uint256(uint8(distroStage));
        unchecked {
            return STAGE_CAP_UNIT * (stage / 2 + (stage == 0 ? 1 : 2));
        }
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account] & MASK48;
    }

    // ---------------------------------------------------------------------
    // Internal balance helpers (snapshot aware)
    // ---------------------------------------------------------------------

    /// Returns `packed` with every stale snapshot slot refreshed so that the
    /// current balance is recorded as the snapshot and the tick markers match
    /// the global ones. Must be called before every balance modification.
    function _refresh(uint256 packed) private view returns (uint256) {
        uint256 t = tick;
        uint256 diff = packed ^ t;
        if (diff & ALL_TICKS_MASK == 0) return packed;
        uint256 bal = packed & MASK48;
        unchecked {
            if (diff & TICK0_MASK != 0) {
                packed =
                    (packed & ~(TICK0_MASK | (MASK48 << 48))) |
                    (t & TICK0_MASK) |
                    (bal << 48);
            }
            if (diff & TICK1_MASK != 0) {
                packed =
                    (packed & ~(TICK1_MASK | (MASK48 << 96))) |
                    (t & TICK1_MASK) |
                    (bal << 96);
            }
            if (diff & TICK2_MASK != 0) {
                packed =
                    (packed & ~(TICK2_MASK | (MASK48 << 144))) |
                    (t & TICK2_MASK) |
                    (bal << 144);
            }
        }
        return packed;
    }

    function _credit(address account, uint256 amount) private {
        uint256 packed = _refresh(balances[account]);
        // Total supply never exceeds 10^14 < 2^48, so the low 48 bits cannot
        // overflow into the snapshot fields.
        balances[account] = packed + amount;
    }

    function _debit(address account, uint256 amount) private {
        uint256 packed = balances[account];
        require(amount <= (packed & MASK48));
        packed = _refresh(packed);
        unchecked {
            balances[account] = packed - amount;
        }
    }

    function _move(address from, address to, uint256 amount) private {
        _debit(from, amount);
        if (to == DAO_KASASI) {
            totalSupply -= amount;
            IDAOKasasi(DAO_KASASI).redeem(payable(from), amount, totalSupply);
        } else {
            _credit(to, amount);
        }
        emit Transfer(from, to, amount);
    }

    // ---------------------------------------------------------------------
    // ERC20
    // ---------------------------------------------------------------------

    function transfer(address to, uint256 amount) external override returns (bool) {
        require(to != address(0));
        require(to != address(this));
        require(to != TCKOK);
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) external override returns (bool) {
        require(to != address(0));
        require(to != address(this));
        require(to != TCKOK);

        uint256 currentAllowance = allowance[from][msg.sender];
        if (currentAllowance != type(uint256).max) {
            require(currentAllowance >= amount);
            unchecked {
                allowance[from][msg.sender] = currentAllowance - amount;
            }
        }
        _move(from, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external override returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function increaseAllowance(address spender, uint256 addedAmount)
        external
        returns (bool)
    {
        uint256 newAmount = allowance[msg.sender][spender] + addedAmount;
        allowance[msg.sender][spender] = newAmount;
        emit Approval(msg.sender, spender, newAmount);
        return true;
    }

    function decreaseAllowance(address spender, uint256 subtractedAmount)
        external
        returns (bool)
    {
        uint256 newAmount = allowance[msg.sender][spender] - subtractedAmount;
        allowance[msg.sender][spender] = newAmount;
        emit Approval(msg.sender, spender, newAmount);
        return true;
    }

    // ---------------------------------------------------------------------
    // ERC20Permit (EIP-2612)
    // ---------------------------------------------------------------------

    bytes32 public constant override DOMAIN_SEPARATOR =
        0xd3b6088e7d58a5742b419d3f22999e21c76cce42f96b85b3fdc54662eb2d445c;
    bytes32 public constant PERMIT_TYPEHASH =
        0x6e71edae12b1b97f4d1f60370fef10105fa2faae0126114a169c64845d6126c9;

    mapping(address => uint256) public override nonces;

    function permit(
        address owner,
        address spender,
        uint256 amount,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        require(deadline >= block.timestamp);
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                DOMAIN_SEPARATOR,
                keccak256(
                    abi.encode(
                        PERMIT_TYPEHASH,
                        owner,
                        spender,
                        amount,
                        nonces[owner]++,
                        deadline
                    )
                )
            )
        );
        address signer = ecrecover(digest, v, r, s);
        require(signer != address(0) && signer == owner);
        allowance[owner][spender] = amount;
        emit Approval(owner, spender, amount);
    }

    // ---------------------------------------------------------------------
    // Distribution
    // ---------------------------------------------------------------------

    DistroStage public override distroStage;

    function incrementDistroStage(DistroStage newStage) external {
        require(msg.sender == DEV_KASASI);
        require(uint256(uint8(newStage)) == uint256(uint8(distroStage)) + 1);
        require(totalMinted == supplyCap());
        if (newStage == DistroStage.FinalUnlock) {
            require(block.timestamp > 1832306400);
        }

        distroStage = newStage;

        if (
            newStage == DistroStage.DAOSaleStart ||
            newStage == DistroStage.DAOAMMStart
        ) {
            uint256 amount = STAGE_CAP_UNIT;
            totalMinted += amount;
            totalSupply += amount;
            _credit(DAO_KASASI, amount);
            emit Transfer(address(this), DAO_KASASI, amount);
        }

        IDAOKasasi(DAO_KASASI).distroStageUpdated(newStage);
    }

    /**
     * @param amountAccount Upper 96 bits: amount, lower 160 bits: recipient.
     */
    function mint(uint256 amountAccount) public {
        require(
            msg.sender == DEV_KASASI ||
                (distroStage == DistroStage.Presale2 &&
                    msg.sender == presale2Contract)
        );
        uint256 amount = amountAccount >> 160;
        address account = address(uint160(amountAccount));

        require(totalMinted + amount <= supplyCap());
        require(account != TCKOK);
        require(account != DAO_KASASI);

        uint256 unlocked = (amount + 3) / 4;
        uint256 locked = amount - unlocked;

        totalMinted += amount;
        totalSupply += amount;

        _credit(account, unlocked);
        _credit(TCKOK, locked);

        emit Transfer(address(this), account, unlocked);
        emit Transfer(address(this), TCKOK, locked);

        KilitliTCKO(TCKOK).mint(account, locked, distroStage);
    }

    function mintBulk(uint256[10] calldata amountAccount) external {
        require(msg.sender == DEV_KASASI);
        for (uint256 i = 0; i < 10; ++i) {
            if (amountAccount[i] != 0) mint(amountAccount[i]);
        }
    }

    function setPresale2Contract(address addr) external {
        require(msg.sender == DEV_KASASI);
        presale2Contract = addr;
    }

    function rescueToken(IERC20 token) external {
        require(msg.sender == DEV_KASASI);
        token.transfer(DAO_KASASI, token.balanceOf(address(this)));
    }

    // ---------------------------------------------------------------------
    // Snapshots
    // ---------------------------------------------------------------------

    function snapshot0BalanceOf(address account) external view returns (uint256) {
        uint256 packed = balances[account];
        if ((packed ^ tick) & TICK0_MASK == 0) return (packed >> 48) & MASK48;
        return packed & MASK48;
    }

    function snapshot1BalanceOf(address account) external view returns (uint256) {
        uint256 packed = balances[account];
        if ((packed ^ tick) & TICK1_MASK == 0) return (packed >> 96) & MASK48;
        return packed & MASK48;
    }

    function snapshot2BalanceOf(address account) external view returns (uint256) {
        uint256 packed = balances[account];
        if ((packed ^ tick) & TICK2_MASK == 0) return (packed >> 144) & MASK48;
        return packed & MASK48;
    }

    function snapshot0() external {
        require(msg.sender == OYLAMA);
        unchecked {
            tick += 1 << 232;
        }
    }

    function snapshot1() external {
        require(msg.sender == OYLAMA);
        uint256 t = tick;
        if (t & TICK1_MASK == TICK1_MASK) {
            tick = t & ~TICK1_MASK;
        } else {
            unchecked {
                tick = t + (1 << 212);
            }
        }
    }

    function snapshot2() external {
        require(msg.sender == OYLAMA);
        uint256 t = tick;
        if (t & TICK2_MASK == TICK2_MASK) {
            tick = t & ~TICK2_MASK;
        } else {
            unchecked {
                tick = t + (1 << 192);
            }
        }
    }
}
