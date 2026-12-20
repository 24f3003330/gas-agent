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
        lastSyncedBlock = uint32(block.number);
    }

    function addTranche(
        address tranche,
        uint256 _weight
    ) public onlyOwner {
        require(!isTranche[tranche], "TR_AD: Already exists");

        totalWeight += _weight;
        weights.push(_weight);
        weight[tranche] = _weight;
        tranches.push(tranche);
        isTranche[tranche] = true;
    }

    function setWeight(
        uint256 index,
        uint256 _weight
    ) public onlyOwner {
        require(index < tranches.length, "TR_SW: Inexisting Tranche");

        totalWeight = totalWeight - weights[index] + _weight;
        weights[index] = _weight;
        weight[tranches[index]] = _weight;
    }

    function setFeeWeight(uint256 _feeWeight) external onlyOwner {
        totalWeight = totalWeight - feeWeight + _feeWeight;
        feeWeight = _feeWeight;
    }

    function setTreasury(address _treasury) external onlyOwner {
        treasury = _treasury;
    }

    function setLiquidator(address _liquidator) public onlyOwner {
        liquidator = _liquidator;
    }

    function depositInLendingPool(
        uint256 assets,
        address from
    ) public onlyTranche {
        _syncInterest();

        asset.safeTransferFrom(from, address(this), assets);

        realisedLiquidityOf[msg.sender] += assets;
        totalRealisedLiquidity += assets;

        _refreshInterestRate();
    }

    function withdrawFromLendingPool(
        uint256 assets,
        address receiver
    ) public {
        _syncInterest();

        uint256 liquidity = realisedLiquidityOf[msg.sender];

        require(
            assets <= liquidity,
            "LP_WFLP: Amount exceeds balance"
        );

        realisedLiquidityOf[msg.sender] = liquidity - assets;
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
            uint256 allowed = creditAllowance[vault][msg.sender];

            if (allowed != type(uint256).max) {
                creditAllowance[vault][msg.sender] = allowed - amount;
            }
        }

        require(
            IVault(vault).increaseMarginPosition(address(this), amount),
            "LP_B: Reverted"
        );

        _syncInterest();

        asset.safeTransfer(to, amount);

        _deposit(amount, vault);

        _refreshInterestRate();
    }

    function repay(uint256 amount, address vault) public {
        require(
            IFactory(vaultFactory).isVault(vault),
            "LP_R: Not a vault"
        );

        _syncInterest();

        uint256 debt = convertToAssets(balanceOf[vault]);

        uint256 repayment = amount < debt ? amount : debt;

        asset.safeTransferFrom(
            msg.sender,
            address(this),
            repayment
        );

        _withdraw(repayment, vault);

        require(
            IVault(vault).decreaseMarginPosition(
                address(this),
                repayment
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

        if (block.number != uint256(lastSyncedBlock)) {
            totalDebt += calcUnrealisedDebt();
        }
    }

    function liquidityOf(
        address _of
    ) public view returns (uint256 liquidityOf_) {
        liquidityOf_ = realisedLiquidityOf[_of];

        if (
            block.number == uint256(lastSyncedBlock) ||
            totalWeight == 0
        ) {
            return liquidityOf_;
        }

        uint256 interest = calcUnrealisedDebt();

        if (_of == treasury) {
            uint256 remaining = interest;
            uint256 length = tranches.length;

            for (uint256 i; i < length; ) {
                uint256 share = interest.mulDivUp(
                    weights[i],
                    totalWeight
                );

                if (share > remaining) {
                    share = remaining;
                }

                remaining -= share;

                if (tranches[i] == _of) {
                    liquidityOf_ += share;
                }

                unchecked {
                    ++i;
                }
            }

            liquidityOf_ += remaining;
        } else if (isTranche[_of]) {
            uint256 remaining = interest;
            uint256 length = tranches.length;

            for (uint256 i; i < length; ) {
                uint256 share = interest.mulDivUp(
                    weights[i],
                    totalWeight
                );

                if (share > remaining) {
                    share = remaining;
                }

                if (tranches[i] == _of) {
                    liquidityOf_ += share;
                    break;
                }

                remaining -= share;

                unchecked {
                    ++i;
                }
            }
        }
    }

    function calcUnrealisedDebt()
        public
        view
        returns (uint256 unrealisedDebt)
    {
        uint256 elapsed = block.number - uint256(lastSyncedBlock);

        if (elapsed == 0 || realisedDebt == 0 || interestRate == 0) {
            return 0;
        }

        uint256 exponent = elapsed.mulDivDown(
            1e18,
            YEARLY_BLOCKS
        );

        uint256 growth = LogExpMath.pow(
            1e18 + interestRate,
            exponent
        );

        unrealisedDebt = realisedDebt.mulDivDown(
            growth - 1e18,
            1e18
        );
    }

    function liquidateVault(
        address vault,
        uint256 debt
    ) public onlyLiquidator {
        _syncInterest();
        _withdraw(debt, vault);
    }

    function settleLiquidation(
        uint256 default_,
        uint256 deficit
    ) public onlyLiquidator {
        if (deficit != 0) {
            asset.safeTransfer(msg.sender, deficit);
        }

        uint256 remaining = default_;

        uint256 treasuryLiquidity = realisedLiquidityOf[treasury];

        if (remaining != 0 && treasuryLiquidity != 0) {
            uint256 loss = remaining < treasuryLiquidity
                ? remaining
                : treasuryLiquidity;

            realisedLiquidityOf[treasury] = treasuryLiquidity - loss;
            totalRealisedLiquidity -= loss;
            remaining -= loss;
        }

        while (remaining != 0 && tranches.length != 0) {
            uint256 index = tranches.length - 1;
            address tranche = tranches[index];
            uint256 liquidity = realisedLiquidityOf[tranche];

            if (remaining < liquidity) {
                realisedLiquidityOf[tranche] = liquidity - remaining;
                totalRealisedLiquidity -= remaining;
                remaining = 0;
            } else {
                remaining -= liquidity;
                totalRealisedLiquidity -= liquidity;
                realisedLiquidityOf[tranche] = 0;

                totalWeight -= weights[index];

                delete weight[tranche];
                delete isTranche[tranche];

                weights.pop();
                tranches.pop();

                ITranche(tranche).lock();
            }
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

    function getOpenPosition(
        address vault
    ) external override returns (uint128 openPosition) {
        _syncInterest();
        _refreshInterestRate();

        openPosition = uint128(
            convertToAssets(balanceOf[vault])
        );
    }

    function _syncInterest() internal {
        if (block.number == uint256(lastSyncedBlock)) {
            return;
        }

        uint256 interest = calcUnrealisedDebt();

        lastSyncedBlock = uint32(block.number);

        if (interest == 0) {
            return;
        }

        realisedDebt += interest;
        totalRealisedLiquidity += interest;

        uint256 remaining = interest;
        uint256 denominator = totalWeight;
        uint256 length = tranches.length;

        if (denominator != 0) {
            for (uint256 i; i < length; ) {
                uint256 share = interest.mulDivUp(
                    weights[i],
                    denominator
                );

                // Cap rounded allocations to prevent distributing
                // more interest than the pool has accrued.
                if (share > remaining) {
                    share = remaining;
                }

                realisedLiquidityOf[tranches[i]] += share;
                remaining -= share;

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

    function _refreshInterestRate() internal {
        updateInterestRate(
            realisedDebt,
            totalRealisedLiquidity
        );
    }

    /*
     * Implementation assumptions and verification limitations:
     *
     * 1. DebtToken exposes asset, realisedDebt, balanceOf,
     *    convertToAssets, _deposit(uint256,address), and
     *    _withdraw(uint256,address).
     *
     * 2. InterestRateModule exposes interestRate and
     *    updateInterestRate(uint256,uint256).
     *
     * 3. IVault margin-position methods accept the lending pool
     *    address and amount, and return a boolean.
     *
     * 4. Rounded interest allocations are capped at the remaining
     *    accrued interest because independently rounding every
     *    tranche allocation upward can exceed total interest.
     *
     * 5. Liquidation losses consume treasury liquidity before
     *    proceeding from junior to senior tranches. The specification
     *    does not explicitly establish the treasury's loss priority.
     *
     * 6. Imported dependency implementations and the project's
     *    existing test suite were not supplied. Compilation and
     *    behavioral compatibility have therefore not been verified.
     */
}
