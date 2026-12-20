// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "../lib/solmate/src/auth/Owned.sol";
import "../lib/solmate/src/mixins/ERC4626.sol";
import {SafeTransferLib} from "../lib/solmate/src/utils/SafeTransferLib.sol";
import "./interfaces/ILendingPool.sol";

contract Tranche is ERC4626, Owned {
    using SafeTransferLib for ERC20;

    ILendingPool public lendingPool;
    bool public locked;

    modifier notLocked() {
        require(!locked, "TRANCHE: LOCKED");
        _;
    }

    constructor(
        address _lendingPool,
        string memory _prefix,
        string memory _prefixSymbol
    )
        ERC4626(
            ILendingPool(_lendingPool).asset(),
            string(
                abi.encodePacked(
                    _prefix,
                    " Arcadia ",
                    ILendingPool(_lendingPool).asset().name()
                )
            ),
            string(
                abi.encodePacked(
                    _prefixSymbol,
                    "arc",
                    ILendingPool(_lendingPool).asset().symbol()
                )
            )
        )
        Owned(msg.sender)
    {
        lendingPool = ILendingPool(_lendingPool);
    }

    function lock() public {
        require(msg.sender == address(lendingPool), "UNAUTHORIZED");
        locked = true;
    }

    function unLock() public onlyOwner {
        locked = false;
    }

    function deposit(
        uint256 assets,
        address receiver
    ) public override notLocked returns (uint256 shares) {
        require((shares = previewDeposit(assets)) != 0, "ZERO_SHARES");

        _executeDeposit(assets, shares, receiver);
    }

    function mint(
        uint256 shares,
        address receiver
    ) public override notLocked returns (uint256 assets) {
        assets = previewMint(shares);

        _executeDeposit(assets, shares, receiver);
    }

    function _executeDeposit(
        uint256 assets,
        uint256 shares,
        address receiver
    ) private {
        lendingPool.depositInLendingPool(assets, msg.sender);

        _mint(receiver, shares);

        emit Deposit(msg.sender, receiver, assets, shares);
    }

    function withdraw(
        uint256 assets,
        address receiver,
        address owner_
    ) public override notLocked returns (uint256 shares) {
        shares = previewWithdraw(assets);

        _spendShareAllowance(owner_, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);
    }

    function redeem(
        uint256 shares,
        address receiver,
        address owner_
    ) public override notLocked returns (uint256 assets) {
        _spendShareAllowance(owner_, shares);

        require((assets = previewRedeem(shares)) != 0, "ZERO_ASSETS");

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);
    }

    function _spendShareAllowance(
        address owner_,
        uint256 shares
    ) private {
        if (msg.sender != owner_) {
            uint256 allowed = allowance[owner_][msg.sender];

            if (allowed != type(uint256).max) {
                allowance[owner_][msg.sender] = allowed - shares;
            }
        }
    }

    function totalAssets()
        public
        view
        override
        returns (uint256 assets)
    {
        assets = lendingPool.liquidityOf(address(this));
    }

    function beforeWithdraw(
        uint256 assets,
        uint256 shares
    ) internal override {}

    function afterDeposit(
        uint256 assets,
        uint256 shares
    ) internal override {}
}

// Optimization and verification notes:
// - Shared deposit and allowance logic extracted into private
//   functions to reduce duplicated bytecode.
// - Redundant address conversion removed from the constructor.
// - Storage layout, checked arithmetic, external call ordering,
//   event ordering, and revert conditions are preserved.
// - No inline assembly or additional imports introduced.
// - Compilation, project tests, and gas benchmarks have not
//   been executed. Actual deployment and execution gas savings
//   depend on compiler settings and optimizer inlining decisions.
