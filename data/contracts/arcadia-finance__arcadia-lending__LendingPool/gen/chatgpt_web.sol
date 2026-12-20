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

/*
 * Integration assumptions:
 * - InterestRateModule exposes interestRate and
 *   _updateInterestRate(uint256, uint256).
 * - Vault margin-position functions accept the underlying asset
 *   address and the amount.
 * - Interest rounding is capped at the remaining accrued interest.
 * - The treasury absorbs residual bad debt after all tranches.
 *
 * The exact historical dependencies and project test suite were
 * unavailable, so compilation and test compatibility are unverified.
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

    mapping(address => mapping(address => uint256))
        public creditAllowance;

    event CreditApproval(
        address indexed vault,
        address indexed beneficiary,
        uint256 amount
    );

    modifier onlyTranche() {
        require(isTranche[msg.sender], "UNAUTHORIZED");
        _;
    }

    modifier onlyLiquidator() {
        require(msg.sender == liquidator, "UNAUTHORIZED");
        _;
    }

    constructor(
        ERC20 _asset,
        address _treasury,
        address _vaultFactory
    )
        Owned(msg.sender)
        TrustedProtocol()
        DebtToken(_asset)
    {
        treasury = _treasury;
        vaultFactory = _vaultFactory;
    }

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

    function setFeeWeight(uint256 _feeWeight)
        external
        onlyOwner
    {
        totalWeight = totalWeight - feeWeight + _feeWeight;
        feeWeight = _feeWeight;
    }

    function setTreasury(address _treasury)
        external
        onlyOwner
    {
        treasury = _treasury;
    }

    function depositInLendingPool(uint256 assets, address from)
        public
        onlyTranche
    {
        _syncPoolInterests();

        asset.safeTransferFrom(from, address(this), assets);

        realisedLiquidityOf[msg.sender] += assets;
        totalRealisedLiquidity += assets;

        _refreshInterestRate();
    }

    function withdrawFromLendingPool(
        uint256 assets,
        address receiver
    ) public {
        _syncPoolInterests();

        uint256 availableLiquidity =
            realisedLiquidityOf[msg.sender];

        require(
            assets <= availableLiquidity,
            "LP_WFLP: Amount exceeds balance"
        );

        realisedLiquidityOf[msg.sender] =
            availableLiquidity - assets;

        totalRealisedLiquidity -= assets;

        asset.safeTransfer(receiver, assets);

        _refreshInterestRate();
    }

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
            uint256 allowed =
                creditAllowance[vault][msg.sender];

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

        _syncPoolInterests();

        asset.safeTransfer(to, amount);

        _deposit(amount, vault);

        _refreshInterestRate();
    }

    function repay(uint256 amount, address vault) public {
        require(
            IFactory(vaultFactory).isVault(vault),
            "LP_R: Not a vault"
        );

        _syncPoolInterests();

        uint256 outstandingDebt = maxWithdraw(vault);

        if (amount > outstandingDebt) {
            amount = outstandingDebt;
        }

        asset.safeTransferFrom(
            msg.sender,
            address(this),
            amount
        );

        _withdraw(amount, address(this), vault);

        require(
            IVault(vault).decreaseMarginPosition(
                address(asset),
                amount
            ),
            "LP_R: Reverted"
        );

        _refreshInterestRate();
    }

    function totalAssets()
        public
        view
        override
        returns (uint256 totalDebt)
    {
        totalDebt = realisedDebt;

        if (lastSyncedBlock != block.number) {
            totalDebt += calcUnrealisedDebt();
        }
    }

    function liquidityOf(address _of)
        public
        view
        returns (uint256 liquidityOf_)
    {
        liquidityOf_ = realisedLiquidityOf[_of];

        if (lastSyncedBlock == block.number) {
            return liquidityOf_;
        }

        if (!isTranche[_of] && _of != treasury) {
            return liquidityOf_;
        }

        uint256 interest = calcUnrealisedDebt();

        if (interest == 0) {
            return liquidityOf_;
        }

        uint256 remaining = interest;
        uint256 currentTotalWeight = totalWeight;

        if (currentTotalWeight != 0) {
            uint256 length = tranches.length;

            for (uint256 i; i < length; ) {
                uint256 share = interest.mulDivUp(
                    weights[i],
                    currentTotalWeight
                );

                if (share > remaining) {
                    share = remaining;
                }

                if (tranches[i] == _of) {
                    liquidityOf_ += share;
                }

                remaining -= share;

                if (remaining == 0) {
                    break;
                }

                unchecked {
                    ++i;
                }
            }
        }

        if (_of == treasury) {
            liquidityOf_ += remaining;
        }
    }

    function calcUnrealisedDebt()
        public
        view
        returns (uint256 unrealisedDebt)
    {
        uint256 debt = realisedDebt;

        if (debt == 0 || lastSyncedBlock == block.number) {
            return 0;
        }

        uint256 rate = interestRate;

        if (rate == 0) {
            return 0;
        }

        uint256 elapsedBlocks =
            block.number - uint256(lastSyncedBlock);

        uint256 exponent =
            (elapsedBlocks * 1e18) / YEARLY_BLOCKS;

        uint256 growthFactor = LogExpMath.pow(
            1e18 + rate,
            exponent
        );

        unrealisedDebt = debt.mulDivDown(
            growthFactor - 1e18,
            1e18
        );
    }

    function setLiquidator(address _liquidator)
        public
        onlyOwner
    {
        liquidator = _liquidator;
    }

    function liquidateVault(uint256, uint256) private pure {}

    function liquidateVault(address vault, uint256 debt)
        public
        onlyLiquidator
    {
        _withdraw(debt, address(this), vault);
    }

    function settleLiquidation(
        uint256 default_,
        uint256 deficit
    ) public onlyLiquidator {
        if (deficit != 0) {
            asset.safeTransfer(liquidator, deficit);
        }

        if (default_ != 0) {
            _writeOffBadDebt(default_);
        }
    }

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

        return (true, address(asset), liquidator);
    }

    function getOpenPosition(address vault)
        external
        override
        returns (uint128 openPosition)
    {
        _syncPoolInterests();

        _refreshInterestRate();

        openPosition = uint128(maxWithdraw(vault));
    }

    function _refreshInterestRate() internal {
        _updateInterestRate(
            realisedDebt,
            totalRealisedLiquidity
        );
    }

    function _syncPoolInterests() internal {
        if (lastSyncedBlock == block.number) {
            return;
        }

        uint256 interest = calcUnrealisedDebt();

        lastSyncedBlock = uint32(block.number);

        if (interest == 0) {
            return;
        }

        realisedDebt += interest;
        totalRealisedLiquidity += interest;

        _distributeInterest(interest);
    }

    function _distributeInterest(uint256 interest)
        internal
    {
        uint256 remaining = interest;
        uint256 currentTotalWeight = totalWeight;

        if (currentTotalWeight != 0) {
            uint256 length = tranches.length;

            for (uint256 i; i < length; ) {
                uint256 trancheInterest = interest.mulDivUp(
                    weights[i],
                    currentTotalWeight
                );

                if (trancheInterest > remaining) {
                    trancheInterest = remaining;
                }

                if (trancheInterest != 0) {
                    realisedLiquidityOf[tranches[i]] +=
                        trancheInterest;

                    remaining -= trancheInterest;
                }

                if (remaining == 0) {
                    break;
                }

                unchecked {
                    ++i;
                }
            }
        }

        if (remaining != 0) {
            realisedLiquidityOf[treasury] += remaining;
        }
    }

    function _writeOffBadDebt(uint256 remaining)
        internal
    {
        uint256 length = tranches.length;

        while (length != 0 && remaining != 0) {
            uint256 index = length - 1;
            address tranche = tranches[index];

            uint256 trancheLiquidity =
                realisedLiquidityOf[tranche];

            if (remaining < trancheLiquidity) {
                realisedLiquidityOf[tranche] =
                    trancheLiquidity - remaining;

                totalRealisedLiquidity -= remaining;

                return;
            }

            remaining -= trancheLiquidity;
            totalRealisedLiquidity -= trancheLiquidity;

            realisedLiquidityOf[tranche] = 0;

            totalWeight -= weights[index];

            delete weight[tranche];
            delete isTranche[tranche];

            weights.pop();
            tranches.pop();

            ITranche(tranche).lock();

            unchecked {
                --length;
            }
        }

        if (remaining != 0) {
            address currentTreasury = treasury;

            uint256 treasuryLiquidity =
                realisedLiquidityOf[currentTreasury];

            uint256 treasuryLoss =
                remaining < treasuryLiquidity
                    ? remaining
                    : treasuryLiquidity;

            realisedLiquidityOf[currentTreasury] =
                treasuryLiquidity - treasuryLoss;

            totalRealisedLiquidity -= treasuryLoss;
        }
    }
}
