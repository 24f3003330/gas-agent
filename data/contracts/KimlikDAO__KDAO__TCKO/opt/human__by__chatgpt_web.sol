// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "./KilitliTCKO.sol";
import "interfaces/Addresses.sol";
import "interfaces/DistroStage.sol";
import "interfaces/IDAOKasasi.sol";
import "interfaces/IERC20Permit.sol";

contract TCKO is IERC20Permit, HasDistroStage {
    mapping(address => mapping(address => uint256)) public override allowance;

    uint256 public override totalSupply;
    uint256 public totalMinted;

    mapping(address => uint256) private balances;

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
        return 100_000_000e6;
    }

    function circulatingSupply() external view returns (uint256) {
        unchecked {
            return totalSupply - (balances[TCKOK] & BALANCE_MASK);
        }
    }

    function supplyCap() public view returns (uint256) {
        return _supplyCap(uint256(distroStage));
    }

    function _supplyCap(uint256 stage) private pure returns (uint256) {
        unchecked {
            return 20_000_000e6 * ((stage >> 1) + (stage == 0 ? 1 : 2));
        }
    }

    function balanceOf(address account)
        external
        view
        override
        returns (uint256)
    {
        return balances[account] & BALANCE_MASK;
    }

    function _validateRecipient(address to) private view {
        require(to != address(0));
        require(to != address(this));
        require(to != TCKOK);
    }

    function transfer(address to, uint256 amount)
        external
        override
        returns (bool)
    {
        _validateRecipient(to);
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) external override returns (bool) {
        _validateRecipient(to);

        uint256 senderAllowance = allowance[from][msg.sender];

        if (senderAllowance != type(uint256).max) {
            allowance[from][msg.sender] = senderAllowance - amount;
        }

        _transfer(from, to, amount);
        return true;
    }

    function _transfer(
        address from,
        address to,
        uint256 amount
    ) private {
        unchecked {
            uint256 t = tick;
            uint256 fromBalance = balances[from];

            require(amount <= (fromBalance & BALANCE_MASK));

            balances[from] = preserve(fromBalance, t) - amount;

            if (to == DAO_KASASI) {
                IDAOKasasi(DAO_KASASI).redeem(
                    payable(from),
                    amount,
                    totalSupply
                );

                // Reload totalSupply after the external call to preserve
                // the original behavior under reentrancy.
                totalSupply -= amount;
            } else {
                // Read the recipient balance after updating the sender
                // to preserve self-transfer behavior.
                balances[to] = preserve(balances[to], t) + amount;
            }
        }

        emit Transfer(from, to, amount);
    }

    function approve(address spender, uint256 amount)
        external
        override
        returns (bool)
    {
        _approve(msg.sender, spender, amount);
        return true;
    }

    function increaseAllowance(address spender, uint256 addedAmount)
        external
        returns (bool)
    {
        _approve(
            msg.sender,
            spender,
            allowance[msg.sender][spender] + addedAmount
        );

        return true;
    }

    function decreaseAllowance(address spender, uint256 subtractedAmount)
        external
        returns (bool)
    {
        _approve(
            msg.sender,
            spender,
            allowance[msg.sender][spender] - subtractedAmount
        );

        return true;
    }

    function _approve(
        address owner,
        address spender,
        uint256 amount
    ) private {
        allowance[owner][spender] = amount;
        emit Approval(owner, spender, amount);
    }

    ///////////////////////////////////////////////////////////////////////////
    //
    // IERC20Permit related fields and methods
    //
    ///////////////////////////////////////////////////////////////////////////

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

        unchecked {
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

            address recovered = ecrecover(digest, v, r, s);

            require(recovered != address(0) && recovered == owner);
        }

        _approve(owner, spender, amount);
    }

    ///////////////////////////////////////////////////////////////////////////
    //
    // DAO related fields and methods
    //
    ///////////////////////////////////////////////////////////////////////////

    DistroStage public override distroStage;

    address private presale2Contract;

    function incrementDistroStage(DistroStage newStage) external {
        require(msg.sender == DEV_KASASI);

        uint256 stage = uint256(distroStage);

        unchecked {
            // A valid DistroStage cannot overflow uint256.
            require(stage + 1 == uint256(newStage));
        }

        uint256 minted = totalMinted;

        require(_supplyCap(stage) == minted, "Mint all!");

        if (newStage == DistroStage.FinalUnlock) {
            require(block.timestamp > 1832306400);
        }

        distroStage = newStage;

        if (
            newStage == DistroStage.DAOSaleStart ||
            newStage == DistroStage.DAOAMMStart
        ) {
            unchecked {
                uint256 amount = 20_000_000e6;

                totalMinted = minted + amount;
                totalSupply += amount;

                balances[DAO_KASASI] =
                    preserve(balances[DAO_KASASI], tick) +
                    amount;

                emit Transfer(address(this), DAO_KASASI, amount);
            }
        }

        IDAOKasasi(DAO_KASASI).distroStageUpdated(newStage);
    }

    function mint(uint256 amountAccount) public {
        require(
            msg.sender == DEV_KASASI ||
                (distroStage == DistroStage.Presale2 &&
                    msg.sender == presale2Contract)
        );

        _mint(amountAccount);
    }

    function _mint(uint256 amountAccount) private {
        uint256 amount = amountAccount >> 160;
        address account = address(uint160(amountAccount));

        DistroStage stage = distroStage;

        // Preserve the checked addition and its original panic behavior.
        uint256 newTotalMinted = totalMinted + amount;

        require(newTotalMinted <= _supplyCap(uint256(stage)));
        require(account != TCKOK);
        require(account != DAO_KASASI);

        unchecked {
            uint256 unlocked = (amount + 3) >> 2;
            uint256 locked = amount - unlocked;
            uint256 t = tick;

            totalMinted = newTotalMinted;
            totalSupply += amount;

            balances[account] =
                preserve(balances[account], t) +
                unlocked;

            balances[TCKOK] =
                preserve(balances[TCKOK], t) +
                locked;

            emit Transfer(address(this), account, unlocked);
            emit Transfer(address(this), TCKOK, locked);

            KilitliTCKO(TCKOK).mint(account, locked, stage);
        }
    }

    function mintBulk(uint256[10] calldata amountAccount) external {
        require(msg.sender == DEV_KASASI);

        // The first five entries are always processed, including zeros.
        // Authorization is already established by the outer require.
        _mint(amountAccount[0]);
        _mint(amountAccount[1]);
        _mint(amountAccount[2]);
        _mint(amountAccount[3]);
        _mint(amountAccount[4]);

        // Subsequent entries terminate processing at the first zero.
        unchecked {
            for (uint256 i = 5; i < 10; ++i) {
                uint256 entry = amountAccount[i];

                if (entry == 0) return;

                _mint(entry);
            }
        }
    }

    function setPresale2Contract(address addr) external {
        require(msg.sender == DEV_KASASI);
        presale2Contract = addr;
    }

    function rescueToken(IERC20 token) external {
        require(msg.sender == DEV_KASASI);

        token.transfer(
            DAO_KASASI,
            token.balanceOf(address(this))
        );
    }

    ///////////////////////////////////////////////////////////////////////////
    //
    // Snapshot related fields and methods
    //
    ///////////////////////////////////////////////////////////////////////////

    uint256 private constant BALANCE_MASK = type(uint48).max;
    uint256 private constant TICK0 = type(uint256).max << 232;
    uint256 private constant TICK1 = ((uint256(1) << 20) - 1) << 212;
    uint256 private constant TICK2 = ((uint256(1) << 20) - 1) << 192;

    uint256 private tick;

    function snapshot0BalanceOf(address account)
        external
        view
        returns (uint256)
    {
        uint256 balance = balances[account];

        return BALANCE_MASK &
            (((balance ^ tick) & TICK0 == 0)
                ? (balance >> 48)
                : balance);
    }

    function snapshot1BalanceOf(address account)
        external
        view
        returns (uint256)
    {
        uint256 balance = balances[account];

        return BALANCE_MASK &
            (((balance ^ tick) & TICK1 == 0)
                ? (balance >> 96)
                : balance);
    }

    function snapshot2BalanceOf(address account)
        external
        view
        returns (uint256)
    {
        uint256 balance = balances[account];

        return BALANCE_MASK &
            (((balance ^ tick) & TICK2 == 0)
                ? (balance >> 144)
                : balance);
    }

    function snapshot0() external {
        require(msg.sender == OYLAMA);

        unchecked {
            tick += uint256(1) << 232;
        }
    }

    function snapshot1() external {
        require(msg.sender == OYLAMA);

        unchecked {
            uint256 t = tick;

            tick =
                (t & ~TICK1) |
                ((t + (uint256(1) << 212)) & TICK1);
        }
    }

    function snapshot2() external {
        require(msg.sender == OYLAMA);

        unchecked {
            uint256 t = tick;

            tick =
                (t & ~TICK2) |
                ((t + (uint256(1) << 192)) & TICK2);
        }
    }

    function preserve(uint256 balance, uint256 t)
        internal
        pure
        returns (uint256)
    {
        uint256 diff = balance ^ t;
        uint256 currentBalance = balance & BALANCE_MASK;

        // Snapshot fields are disjoint, so the original tick difference
        // and current balance can be reused for all three snapshots.
        if (diff & TICK0 != 0) {
            balance =
                (balance & ~(BALANCE_MASK << 48)) |
                (currentBalance << 48);

            balance ^= diff & TICK0;
        }

        if (diff & TICK1 != 0) {
            balance =
                (balance & ~(BALANCE_MASK << 96)) |
                (currentBalance << 96);

            balance ^= diff & TICK1;
        }

        if (diff & TICK2 != 0) {
            balance =
                (balance & ~(BALANCE_MASK << 144)) |
                (currentBalance << 144);

            balance ^= diff & TICK2;
        }

        return balance;
    }
}

// Optimization decisions:
// - Consolidated transfer and approval logic to reduce deployment bytecode.
// - Removed redundant authorization checks from bulk minting.
// - Cached distribution stage, total minted supply and snapshot values.
// - Replaced conditional snapshot tick wrapping with masked arithmetic.
// - Preserved storage layout, checked arithmetic and external-call ordering.
// - Used no inline assembly.
//
// Verification limitation:
// Compilation, project tests and comparative gas benchmarks have not been
// executed against the project's dependencies and compiler configuration.
