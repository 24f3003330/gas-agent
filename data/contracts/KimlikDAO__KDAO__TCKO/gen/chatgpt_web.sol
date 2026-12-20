// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "./KilitliTCKO.sol";
import "interfaces/Addresses.sol";
import "interfaces/DistroStage.sol";
import "interfaces/IDAOKasasi.sol";
import "interfaces/IERC20Permit.sol";

contract TCKO is IERC20Permit, HasDistroStage {
    uint256 private constant BALANCE_MASK = type(uint48).max;
    uint256 private constant TICK0_MASK = uint256(type(uint24).max) << 232;
    uint256 private constant TICK1_MASK = uint256(0xfffff) << 212;
    uint256 private constant TICK2_MASK = uint256(0xfffff) << 192;
    uint256 private constant ROUND_SUPPLY = 20_000_000 * 10 ** 6;

    mapping(address => mapping(address => uint256)) public override allowance;

    uint256 public override totalSupply;
    uint256 public totalMinted;

    mapping(address => uint256) private balances;

    bytes32 public constant override DOMAIN_SEPARATOR =
        0xd3b6088e7d58a5742b419d3f22999e21c76cce42f96b85b3fdc54662eb2d445c;

    bytes32 public constant PERMIT_TYPEHASH =
        0x6e71edae12b1b97f4d1f60370fef10105fa2faae0126114a169c64845d6126c9;

    mapping(address => uint256) public override nonces;

    DistroStage public override distroStage;

    address private presale2Contract;
    uint256 private tick;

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
        return 100_000_000 * 10 ** 6;
    }

    function circulatingSupply() external view returns (uint256) {
        return totalSupply - uint48(balances[TCKOK]);
    }

    function supplyCap() public view returns (uint256) {
        return _supplyCap(distroStage);
    }

    function _supplyCap(DistroStage stage) private pure returns (uint256) {
        uint256 s = uint256(stage);

        unchecked {
            return ROUND_SUPPLY * ((s >> 1) + (s == 0 ? 1 : 2));
        }
    }

    function balanceOf(address account)
        external
        view
        override
        returns (uint256)
    {
        return uint48(balances[account]);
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

        uint256 allowed = allowance[from][msg.sender];

        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount;
        }

        _transfer(from, to, amount);

        return true;
    }

    function _validateRecipient(address to) private view {
        require(
            to != address(0) &&
            to != address(this) &&
            to != TCKOK
        );
    }

    function _transfer(
        address from,
        address to,
        uint256 amount
    ) private {
        uint256 packed = balances[from];
        uint256 currentBalance = uint48(packed);

        require(currentBalance >= amount);

        uint256 currentTick = tick;

        unchecked {
            balances[from] = _checkpoint(packed, currentTick) - amount;
        }

        if (to == DAO_KASASI) {
            totalSupply -= amount;

            IDAOKasasi(DAO_KASASI).redeem(
                payable(from),
                amount,
                totalSupply
            );
        } else {
            _credit(to, amount, currentTick);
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

    function permit(
        address owner,
        address spender,
        uint256 amount,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        require(block.timestamp <= deadline);

        uint256 nonce = nonces[owner];

        bytes32 structHash = keccak256(
            abi.encode(
                PERMIT_TYPEHASH,
                owner,
                spender,
                amount,
                nonce,
                deadline
            )
        );

        bytes32 digest = keccak256(
            abi.encodePacked(
                hex"1901",
                DOMAIN_SEPARATOR,
                structHash
            )
        );

        address signer = ecrecover(digest, v, r, s);

        require(signer != address(0) && signer == owner);

        nonces[owner] = nonce + 1;

        _approve(owner, spender, amount);
    }

    function incrementDistroStage(DistroStage newStage) external {
        require(msg.sender == DEV_KASASI);

        DistroStage oldStage = distroStage;

        require(uint256(newStage) == uint256(oldStage) + 1);
        require(totalMinted == _supplyCap(oldStage));

        if (newStage == DistroStage.FinalUnlock) {
            require(block.timestamp > 1832306400);
        }

        distroStage = newStage;

        if (
            newStage == DistroStage.DAOSaleStart ||
            newStage == DistroStage.DAOAMMStart
        ) {
            totalMinted += ROUND_SUPPLY;
            totalSupply += ROUND_SUPPLY;

            _credit(DAO_KASASI, ROUND_SUPPLY, tick);

            emit Transfer(address(this), DAO_KASASI, ROUND_SUPPLY);
        }

        IDAOKasasi(DAO_KASASI).distroStageUpdated(newStage);
    }

    function mint(uint256 amountAccount) public {
        DistroStage stage = distroStage;

        require(
            msg.sender == DEV_KASASI ||
            (
                stage == DistroStage.Presale2 &&
                msg.sender == presale2Contract
            )
        );

        _mint(amountAccount, stage);
    }

    function _mint(
        uint256 amountAccount,
        DistroStage stage
    ) private {
        uint256 amount = amountAccount >> 160;
        address account = address(uint160(amountAccount));

        uint256 minted = totalMinted + amount;

        require(minted <= _supplyCap(stage));
        require(account != TCKOK && account != DAO_KASASI);

        uint256 unlocked;
        uint256 locked;

        unchecked {
            unlocked = (amount + 3) >> 2;
            locked = amount - unlocked;
        }

        totalMinted = minted;
        totalSupply += amount;

        uint256 currentTick = tick;

        _credit(account, unlocked, currentTick);
        _credit(TCKOK, locked, currentTick);

        emit Transfer(address(this), account, unlocked);
        emit Transfer(address(this), TCKOK, locked);

        KilitliTCKO(TCKOK).mint(account, locked, stage);
    }

    function mintBulk(uint256[10] calldata amountAccount) external {
        require(msg.sender == DEV_KASASI);

        for (uint256 i; i < 10; ) {
            uint256 entry = amountAccount[i];

            if (entry != 0) {
                _mint(entry, distroStage);
            }

            unchecked {
                ++i;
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

    function snapshot0BalanceOf(address account)
        external
        view
        returns (uint256)
    {
        uint256 packed = balances[account];
        uint256 currentTick = tick;

        if (
            (currentTick & TICK0_MASK) != 0 &&
            ((packed ^ currentTick) & TICK0_MASK) == 0
        ) {
            return uint48(packed >> 48);
        }

        return uint48(packed);
    }

    function snapshot1BalanceOf(address account)
        external
        view
        returns (uint256)
    {
        uint256 packed = balances[account];
        uint256 currentTick = tick;

        if (
            (currentTick & TICK1_MASK) != 0 &&
            ((packed ^ currentTick) & TICK1_MASK) == 0
        ) {
            return uint48(packed >> 96);
        }

        return uint48(packed);
    }

    function snapshot2BalanceOf(address account)
        external
        view
        returns (uint256)
    {
        uint256 packed = balances[account];
        uint256 currentTick = tick;

        if (
            (currentTick & TICK2_MASK) != 0 &&
            ((packed ^ currentTick) & TICK2_MASK) == 0
        ) {
            return uint48(packed >> 144);
        }

        return uint48(packed);
    }

    function snapshot0() external {
        require(msg.sender == OYLAMA);

        tick += uint256(1) << 232;
    }

    function snapshot1() external {
        require(msg.sender == OYLAMA);

        uint256 currentTick = tick;

        unchecked {
            tick =
                (currentTick & ~TICK1_MASK) |
                ((currentTick + (uint256(1) << 212)) & TICK1_MASK);
        }
    }

    function snapshot2() external {
        require(msg.sender == OYLAMA);

        uint256 currentTick = tick;

        unchecked {
            tick =
                (currentTick & ~TICK2_MASK) |
                ((currentTick + (uint256(1) << 192)) & TICK2_MASK);
        }
    }

    function _credit(
        address account,
        uint256 amount,
        uint256 currentTick
    ) private {
        uint256 packed = balances[account];

        // The maximum token supply fits within 48 bits.
        unchecked {
            balances[account] =
                _checkpoint(packed, currentTick) + amount;
        }
    }

    function _checkpoint(
        uint256 packed,
        uint256 currentTick
    ) private pure returns (uint256) {
        uint256 changed = packed ^ currentTick;
        uint256 currentBalance = uint48(packed);

        if ((changed & TICK0_MASK) != 0) {
            packed =
                (packed & ~(TICK0_MASK | (BALANCE_MASK << 48))) |
                (currentTick & TICK0_MASK) |
                (currentBalance << 48);
        }

        if ((changed & TICK1_MASK) != 0) {
            packed =
                (packed & ~(TICK1_MASK | (BALANCE_MASK << 96))) |
                (currentTick & TICK1_MASK) |
                (currentBalance << 96);
        }

        if ((changed & TICK2_MASK) != 0) {
            packed =
                (packed & ~(TICK2_MASK | (BALANCE_MASK << 144))) |
                (currentTick & TICK2_MASK) |
                (currentBalance << 144);
        }

        return packed;
    }

    /*
     * Implementation notes:
     *
     * - Bare require statements are used because the specification
     *   does not provide custom errors or explicit revert strings.
     * - Redemption receives totalSupply after the redeemed amount
     *   has been deducted, following the specified state-change order.
     * - Snapshot balances use lazy checkpointing with historical
     *   balances at bit offsets 48, 96 and 144 respectively.
     * - Zero tick markers are treated as inactive snapshots.
     *   Finite-width tick rollover can cause historical marker
     *   collisions, an inherent limitation of the specified packing.
     * - The imported interfaces and project test suite were not
     *   available for compilation or execution verification.
     */
}
