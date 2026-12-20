pragma solidity ^0.8.13;

import {Owned} from "../lib/solmate/src/auth/Owned.sol";
import {Auth} from "../lib/solmate/src/auth/Auth.sol";
import {ERC20, ERC4626} from "../lib/solmate/src/mixins/ERC4626.sol";
import {SafeTransferLib} from "../lib/solmate/src/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "../lib/solmate/src/utils/FixedPointMathLib.sol";
import {LogExpMath} from "./utils/LogExpMath.sol";
import "./interfaces/ITranche.sol";
import "./interfaces/IFactory.sol";
import "./interfaces/IVault.sol";
import "./interfaces/ILendingPool.sol";
import {TrustedProtocol} from "./TrustedProtocol.sol";
import {DebtToken} from "./DebtToken.sol";
import {InterestRateModule} from "./libraries/InterestRateModule.sol";

/**
 * @title Lending Pool
 * @author Arcadia Finance
 * @notice Provides liquidity and manages loans for a certain asset.
 * @dev Gas optimizations preserve storage layout, external call ordering,
 *      checked arithmetic where necessary, and the existing interface.
 *      Compilation, test-suite execution and gas measurements have not
 *      been performed against the project's dependencies.
 */
contract LendingPool is Owned, TrustedProtocol, DebtToken, InterestRateModule {
    using SafeTransferLib for ERC20;
    using FixedPointMathLib for uint256;

    uint256 public constant YEARLY_BLOCKS = 2_628_000;

    uint32 public lastSyncedBlock;
    uint256 public totalWeight;
    uint256 public totalRealisedLiquidity;
    uint256 public feeWeight;

    address public treasury;
    address public liquidator;
    address public vaultFactory;

    uint256[] public weights;
    address[] public tranches;

    mapping(address => bool) public isTranche;
    mapping(address => uint256) public weight;
    mapping(address => uint256) public realisedLiquidityOf;
    mapping(address => mapping(address => uint256)) public creditAllowance;

    event CreditApproval(
        address indexed vault,
        address indexed beneficiary,
        uint256 amount
    );

    modifier onlyLiquidator() {
        require(liquidator == msg.sender, "UNAUTHORIZED");
        _;
    }

    modifier onlyTranche() {
        require(isTranche[msg.sender], "UNAUTHORIZED");
        _;
    }

    constructor(ERC20 _asset, address _treasury, address _vaultFactory)
        Owned(msg.sender)
        TrustedProtocol()
        DebtToken(_asset)
    {
        treasury = _treasury;
        vaultFactory = _vaultFactory;
    }

    /* //////////////////////////////////////////////////////////////
                            TRANCHES LOGIC
    ////////////////////////////////////////////////////////////// */

    function addTranche(address tranche, uint256 _weight)
        public
        onlyOwner
    {
        require(!isTranche[tranche], "TR_AD: Already exists");

        totalWeight += _weight;
        weights.push(_weight);
        weight[tranche] = _weight;
        tranches.push(tranche);
        isTranche[tranche] = true;
    }

    function setWeight(uint256 index, uint256 _weight)
        public
        onlyOwner
    {
        require(
            index < tranches.length,
            "TR_SW: Inexisting Tranche"
        );

        totalWeight = totalWeight - weights[index] + _weight;
        weights[index] = _weight;
        weight[tranches[index]] = _weight;
    }

    function _popTranche(uint256 index, address tranche) internal {
        totalWeight -= weights[index];
        isTranche[tranche] = false;
        weights.pop();
        tranches.pop();
    }

    /* //////////////////////////////////////////////////////////////
                    PROTOCOL FEE CONFIGURATION
    ////////////////////////////////////////////////////////////// */

    function setFeeWeight(uint256 _feeWeight)
        external
        onlyOwner
    {
        totalWeight = totalWeight - feeWeight + _feeWeight;
        feeWeight = _feeWeight;
    }

    function setTreasury(address _treasury) external onlyOwner {
        treasury = _treasury;
    }

    /* //////////////////////////////////////////////////////////////
                        DEPOSIT/WITHDRAWAL LOGIC
    ////////////////////////////////////////////////////////////// */

    function depositInLendingPool(uint256 assets, address from)
        public
        onlyTranche
    {
        _syncInterests();

        asset.transferFrom(from, address(this), assets);

        unchecked {
            realisedLiquidityOf[msg.sender] += assets;
            totalRealisedLiquidity += assets;
        }

        updateInterestRate();
    }

    function withdrawFromLendingPool(
        uint256 assets,
        address receiver
    ) public {
        _syncInterests();

        // Cache the balance to avoid a redundant storage read.
        uint256 balance = realisedLiquidityOf[msg.sender];

        require(
            balance >= assets,
            "LP_WFLP: Amount exceeds balance"
        );

        // The preceding require guarantees subtraction cannot underflow.
        unchecked {
            realisedLiquidityOf[msg.sender] = balance - assets;
        }

        // Retain the original checked subtraction.
        totalRealisedLiquidity -= assets;

        asset.safeTransfer(receiver, assets);

        updateInterestRate();
    }

    /* //////////////////////////////////////////////////////////////
                            LENDING LOGIC
    ////////////////////////////////////////////////////////////// */

    function approveBeneficiary(
        address beneficiary,
        uint256 amount,
        address vault
    ) public returns (bool) {
        require(
            IFactory(vaultFactory).isVault(vault),
            "LP_AB: Not a vault"
        );

        require(
            IVault(vault).owner() == msg.sender,
            "LP_AB: UNAUTHORIZED"
        );

        creditAllowance[vault][beneficiary] = amount;

        emit CreditApproval(vault, beneficiary, amount);

        return true;
    }

    function borrow(
        uint256 amount,
        address vault,
        address to
    ) public {
        require(
            IFactory(vaultFactory).isVault(vault),
            "LP_B: Not a vault"
        );

        if (IVault(vault).owner() != msg.sender) {
            uint256 allowed = creditAllowance[vault][msg.sender];

            if (allowed != type(uint256).max) {
                creditAllowance[vault][msg.sender] =
                    allowed - amount;
            }
        }

        require(
            IVault(vault).increaseMarginPosition(
                address(asset),
                amount
            ),
            "LP_B: Reverted"
        );

        _syncInterests();

        asset.safeTransfer(to, amount);

        if (amount != 0) {
            _deposit(amount, vault);
        }

        updateInterestRate();
    }

    function repay(uint256 amount, address vault) public {
        require(
            IFactory(vaultFactory).isVault(vault),
            "LP_R: Not a vault"
        );

        _syncInterests();

        uint256 vaultDebt = maxWithdraw(vault);
        uint256 transferAmount =
            vaultDebt > amount ? amount : vaultDebt;

        asset.transferFrom(
            msg.sender,
            address(this),
            transferAmount
        );

        _withdraw(transferAmount, vault, vault);

        require(
            IVault(vault).decreaseMarginPosition(
                address(asset),
                transferAmount
            ),
            "LP_R: Reverted"
        );

        updateInterestRate();
    }

    /* //////////////////////////////////////////////////////////////
                            ACCOUNTING LOGIC
    ////////////////////////////////////////////////////////////// */

    function totalAssets()
        public
        view
        override
        returns (uint256 totalDebt)
    {
        // Share the realised debt load between both execution paths.
        totalDebt = realisedDebt;

        if (lastSyncedBlock != uint32(block.number)) {
            totalDebt += calcUnrealisedDebt();
        }
    }

    function liquidityOf(address _of)
        public
        view
        returns (uint256 liquidityOf_)
    {
        if (lastSyncedBlock != uint32(block.number)) {
            uint256 interest = calcUnrealisedDebt().mulDivUp(
                weight[_of],
                totalWeight
            );

            liquidityOf_ = realisedLiquidityOf[_of] + interest;
        } else {
            liquidityOf_ = realisedLiquidityOf[_of];
        }
    }

    /* //////////////////////////////////////////////////////////////
                            INTERESTS LOGIC
    ////////////////////////////////////////////////////////////// */

    function _syncInterests() internal {
        uint32 currentBlock = uint32(block.number);

        if (lastSyncedBlock != currentBlock) {
            uint256 unrealisedDebt = calcUnrealisedDebt();

            lastSyncedBlock = currentBlock;

            unchecked {
                realisedDebt += unrealisedDebt;
            }

            _syncInterestsToLiquidityProviders(unrealisedDebt);
        }
    }

    function calcUnrealisedDebt()
        public
        view
        returns (uint256 unrealisedDebt)
    {
        unchecked {
            uint256 base = 1e18 + interestRate;

            uint256 exponent =
                ((block.number - lastSyncedBlock) * 1e18)
                    / YEARLY_BLOCKS;

            unrealisedDebt =
                (realisedDebt
                    * (LogExpMath.pow(base, exponent) - 1e18))
                    / 1e18;
        }
    }

    function _syncInterestsToLiquidityProviders(uint256 assets)
        internal
    {
        uint256 remainingAssets = assets;

        // No external calls occur in this loop, so these storage
        // values cannot change during its execution.
        uint256 length = tranches.length;

        if (length != 0) {
            uint256 cachedTotalWeight = totalWeight;

            for (uint256 i; i < length;) {
                uint256 trancheShare = assets.mulDivUp(
                    weights[i],
                    cachedTotalWeight
                );

                unchecked {
                    realisedLiquidityOf[tranches[i]] +=
                        trancheShare;

                    remainingAssets -= trancheShare;

                    ++i;
                }
            }
        }

        unchecked {
            totalRealisedLiquidity += assets;

            realisedLiquidityOf[treasury] += remainingAssets;
        }
    }

    /* //////////////////////////////////////////////////////////////
                        INTEREST RATE LOGIC
    ////////////////////////////////////////////////////////////// */

    function updateInterestRate() internal {
        // Preserve this synchronization because external calls in
        // preceding operations may have affected contract state.
        _syncInterests();

        _updateInterestRate(
            realisedDebt,
            totalRealisedLiquidity
        );
    }

    /* //////////////////////////////////////////////////////////////
                            LIQUIDATION LOGIC
    ////////////////////////////////////////////////////////////// */

    function setLiquidator(address _liquidator)
        public
        onlyOwner
    {
        liquidator = _liquidator;
    }

    function liquidateVault(address vault, uint256 debt)
        public
        onlyLiquidator
    {
        _withdraw(debt, vault, vault);
    }

    function settleLiquidation(
        uint256 default_,
        uint256 deficit
    ) public onlyLiquidator {
        if (deficit != 0) {
            asset.transfer(liquidator, deficit);
        }

        _processDefault(default_);
    }

    function _processDefault(uint256 assets) internal {
        uint256 liquidity = totalRealisedLiquidity;

        if (liquidity < assets) {
            assets = liquidity;
        }

        for (uint256 i = tranches.length; i > 0;) {
            unchecked {
                --i;
            }

            address tranche = tranches[i];
            uint256 maxBurned = realisedLiquidityOf[tranche];

            if (assets < maxBurned) {
                // The branch condition guarantees that this
                // subtraction cannot underflow.
                unchecked {
                    realisedLiquidityOf[tranche] =
                        maxBurned - assets;
                }

                totalRealisedLiquidity -= assets;

                break;
            } else {
                ITranche(tranche).lock();

                // Do not reuse cached balances after lock().
                // The external call may modify contract state.
                realisedLiquidityOf[tranche] -= maxBurned;
                totalRealisedLiquidity -= maxBurned;

                _popTranche(i, tranche);

                // assets >= maxBurned is guaranteed by the branch.
                unchecked {
                    assets -= maxBurned;
                }
            }
        }
    }

    /* //////////////////////////////////////////////////////////////
                            VAULT LOGIC
    ////////////////////////////////////////////////////////////// */

    function openMarginAccount()
        external
        view
        override
        returns (
            bool success,
            address baseCurrency,
            address liquidator_
        )
    {
        require(
            IFactory(vaultFactory).isVault(msg.sender),
            "LP_OMA: Not a vault"
        );

        success = true;
        baseCurrency = address(asset);
        liquidator_ = liquidator;
    }

    function getOpenPosition(address vault)
        external
        override
        returns (uint128 openPosition)
    {
        updateInterestRate();

        openPosition = uint128(maxWithdraw(vault));
    }
}
