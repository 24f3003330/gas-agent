pragma solidity ^0.8.13;

import "../lib/solmate/src/auth/Owned.sol";
import "../lib/solmate/src/mixins/ERC4626.sol";
import {SafeTransferLib} from "../lib/solmate/src/utils/SafeTransferLib.sol";
import "./interfaces/ILendingPool.sol";

contract Tranche is ERC4626, Owned {
    using SafeTransferLib for ERC20;

    ILendingPool public immutable lendingPool;
    bool public locked;

    modifier notLocked() {
        _checkNotLocked();
        _;
    }

    function _checkNotLocked() private view {
        require(!locked, "TRANCHE: LOCKED");
    }

    constructor(
        address _lendingPool,
        string memory _prefix,
        string memory _prefixSymbol
    )
        ERC4626(
            ILendingPool(_lendingPool).asset(),
            string(abi.encodePacked(_prefix, " Arcadia ", ILendingPool(_lendingPool).asset().name())),
            string(abi.encodePacked(_prefixSymbol, "arc", ILendingPool(_lendingPool).asset().symbol()))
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

    function deposit(uint256 assets, address receiver) public override notLocked returns (uint256 shares) {
        shares = previewDeposit(assets);
        require(shares != 0, "ZERO_SHARES");

        lendingPool.depositInLendingPool(assets, msg.sender);

        _mint(receiver, shares);

        emit Deposit(msg.sender, receiver, assets, shares);
    }

    function mint(uint256 shares, address receiver) public override notLocked returns (uint256 assets) {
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

        _spendAllowance(owner_, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);
    }

    function redeem(
        uint256 shares,
        address receiver,
        address owner_
    ) public override notLocked returns (uint256 assets) {
        _spendAllowance(owner_, shares);

        assets = previewRedeem(shares);
        require(assets != 0, "ZERO_ASSETS");

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);
    }

    function _spendAllowance(address owner_, uint256 shares) private {
        if (msg.sender != owner_) {
            uint256 allowed = allowance[owner_][msg.sender];

            if (allowed != type(uint256).max) {
                allowance[owner_][msg.sender] = allowed - shares;
            }
        }
    }

    function totalAssets() public view override returns (uint256 assets) {
        return lendingPool.liquidityOf(address(this));
    }

    function beforeWithdraw(uint256 assets, uint256 shares) internal virtual override {}

    function afterDeposit(uint256 assets, uint256 shares) internal virtual override {}
}
