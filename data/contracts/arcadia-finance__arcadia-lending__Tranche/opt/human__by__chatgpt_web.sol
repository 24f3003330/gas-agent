pragma solidity ^0.8.13;

import "../lib/solmate/src/auth/Owned.sol";
import "../lib/solmate/src/mixins/ERC4626.sol";
import {SafeTransferLib} from "../lib/solmate/src/utils/SafeTransferLib.sol";
import "./interfaces/ILendingPool.sol";

/**
 * @title tranche
 * @author Arcadia Finance
 * @notice The Logic to provide Lending for a lending pool for a certain ERC20 token
 * @dev Protocol is according the ERC4626 standard, with a certain ERC20 as underlying
 */
contract Tranche is ERC4626, Owned {
    using SafeTransferLib for ERC20;

    ILendingPool public lendingPool;
    bool public locked;

    modifier notLocked() {
        require(!locked, "TRANCHE: LOCKED");
        _;
    }

    constructor(address _lendingPool, string memory _prefix, string memory _prefixSymbol)
        ERC4626(
            ILendingPool(address(_lendingPool)).asset(),
            string(abi.encodePacked(_prefix, " Arcadia ", ILendingPool(_lendingPool).asset().name())),
            string(abi.encodePacked(_prefixSymbol, "arc", ILendingPool(_lendingPool).asset().symbol()))
        )
        Owned(msg.sender)
    {
        lendingPool = ILendingPool(_lendingPool);
    }

    /*//////////////////////////////////////////////////////////////
                        LOCKING LOGIC
    //////////////////////////////////////////////////////////////*/

    function lock() public {
        require(msg.sender == address(lendingPool), "UNAUTHORIZED");
        locked = true;
    }

    function unLock() public onlyOwner {
        locked = false;
    }

    /*//////////////////////////////////////////////////////////////
                        DEPOSIT/WITHDRAWAL LOGIC
    //////////////////////////////////////////////////////////////*/

    function deposit(uint256 assets, address receiver)
        public
        override
        notLocked
        returns (uint256 shares)
    {
        require((shares = previewDeposit(assets)) != 0, "ZERO_SHARES");

        _depositToPool(assets, shares, receiver);
    }

    function mint(uint256 shares, address receiver)
        public
        override
        notLocked
        returns (uint256 assets)
    {
        assets = previewMint(shares);

        _depositToPool(assets, shares, receiver);
    }

    function withdraw(uint256 assets, address receiver, address owner_)
        public
        override
        notLocked
        returns (uint256 shares)
    {
        shares = previewWithdraw(assets);

        _spendTrancheAllowance(owner_, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);
    }

    function redeem(uint256 shares, address receiver, address owner_)
        public
        override
        notLocked
        returns (uint256 assets)
    {
        _spendTrancheAllowance(owner_, shares);

        require((assets = previewRedeem(shares)) != 0, "ZERO_ASSETS");

        _burn(owner_, shares);

        emit Withdraw(msg.sender, receiver, owner_, assets, shares);

        lendingPool.withdrawFromLendingPool(assets, receiver);
    }

    /*//////////////////////////////////////////////////////////////
                        INTERNAL SHARED LOGIC
    //////////////////////////////////////////////////////////////*/

    function _depositToPool(
        uint256 assets,
        uint256 shares,
        address receiver
    ) private {
        // Preserve the external transfer before minting.
        lendingPool.depositInLendingPool(assets, msg.sender);

        _mint(receiver, shares);

        emit Deposit(msg.sender, receiver, assets, shares);
    }

    function _spendTrancheAllowance(
        address owner_,
        uint256 shares
    ) private {
        if (msg.sender != owner_) {
            uint256 allowed = allowance[owner_][msg.sender];

            if (allowed != type(uint256).max) {
                // Preserve checked arithmetic and its original panic behavior.
                allowance[owner_][msg.sender] = allowed - shares;
            }
        }
    }

    /*//////////////////////////////////////////////////////////////
                            ACCOUNTING LOGIC
    //////////////////////////////////////////////////////////////*/

    function totalAssets() public view override returns (uint256 assets) {
        assets = lendingPool.liquidityOf(address(this));
    }

    /*//////////////////////////////////////////////////////////////
                          INTERNAL HOOKS LOGIC
    //////////////////////////////////////////////////////////////*/

    function beforeWithdraw(uint256 assets, uint256 shares) internal override {}

    function afterDeposit(uint256 assets, uint256 shares) internal override {}

    /*
     * Optimization notes:
     * - Removed redundant explicit initialization of locked to false.
     * - Consolidated duplicate deposit and allowance-handling logic
     *   to potentially reduce deployed bytecode size.
     * - Preserved storage layout, constructor calls, checked arithmetic,
     *   external call ordering, event ordering and public interfaces.
     * - No inline assembly or unchecked arithmetic introduced.
     * - Compilation, behavioral equivalence and gas savings have not
     *   been verified against the project's dependencies or test suite.
     *   Runtime gas improvements depend on compiler optimization settings
     *   and whether the private helper functions are inlined.
     */
}
