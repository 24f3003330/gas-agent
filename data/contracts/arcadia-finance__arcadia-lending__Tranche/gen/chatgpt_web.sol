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
            ILendingPool(address(_lendingPool)).asset(),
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

        lendingPool.depositInLendingPool(assets, msg.sender);

        _mint(receiver, shares);

        emit Deposit(msg.sender, receiver, assets, shares);
    }

    function mint(
        uint256 shares,
        address receiver
    ) public override notLocked returns (uint256 assets) {
        assets = previewMint(shares);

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

        if (msg.sender != owner_) {
            uint256 allowed = allowance[owner_][msg.sender];

            if (allowed != type(uint256).max) {
                allowance[owner_][msg.sender] = allowed - shares;
            }
        }

        lendingPool.withdrawFromLendingPool(assets, receiver);

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);
    }

    function redeem(
        uint256 shares,
        address receiver,
        address owner_
    ) public override notLocked returns (uint256 assets) {
        if (msg.sender != owner_) {
            uint256 allowed = allowance[owner_][msg.sender];

            if (allowed != type(uint256).max) {
                allowance[owner_][msg.sender] = allowed - shares;
            }
        }

        require((assets = previewRedeem(shares)) != 0, "ZERO_ASSETS");

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);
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

// Verification note:
// Compilation and project tests have not been executed.
// Ownership checks, share decimals, and balance checks follow
// the imported Solmate implementations.
// Insufficient finite allowance reverts through Solidity's
// checked arithmetic, consistent with standard Solmate ERC4626.
