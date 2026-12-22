pragma solidity ^0.8.13;

import {ERC20, SafeTransferLib, ERC4626} from "@solmate/mixins/ERC4626.sol";
import {ReentrancyGuard} from "@solmate/utils/ReentrancyGuard.sol";
import {SafeCastLib} from "@solmate/utils/SafeCastLib.sol";

contract VeSUSHI is ERC4626, ReentrancyGuard {
    using SafeCastLib for uint256;
    using SafeTransferLib for ERC20;

    // ---------- Events ----------
    event VeSushiDeployed(ERC20 indexed sushi, address veSUSHI);
    event DelegateChanged(address indexed delegator, address indexed fromDelegate, address indexed toDelegate);
    event DelegateVotesChanged(address indexed delegate, uint256 previousBalance, uint256 newBalance);

    // ---------- Checkpoint storage ----------
    struct Checkpoint {
        uint64 fromTimestamp;
        uint192 votes;
    }

    mapping(address => mapping(uint256 => Checkpoint)) public checkpoints; // public getter
    mapping(address => uint256) public numCheckpoints; // public getter

    // ---------- Delegation ----------
    mapping(address => address) private _delegates; // delegator => delegatee (zero means self)

    // ---------- Constructor ----------
    constructor(ERC20 _sushi)
        ERC4626(
            _sushi,
            string(abi.encodePacked("Vote-escrowed ", _sushi.name())),
            string(abi.encodePacked("ve", _sushi.symbol()))
        )
    {
        emit VeSushiDeployed(_sushi, address(this));
    }

    // ---------- ERC4626 Overrides ----------
    function totalAssets() public view override returns (uint256) {
        return asset.balanceOf(address(this));
    }

    function depositSushi(uint256 sushiAmount, address receiver) external nonReentrant returns (uint256 shares) {
        require(receiver != address(0), "ZERO_ADDRESS");
        asset.safeTransferFrom(msg.sender, address(this), sushiAmount);
        shares = previewDeposit(sushiAmount);
        _deposit(msg.sender, receiver, sushiAmount, shares);
        _moveDelegateVotes(address(0), _actualDelegate(receiver), shares);
    }

    function mintVeSushi(uint256 veSushiAmount, address receiver) external nonReentrant returns (uint256 assets) {
        require(receiver != address(0), "ZERO_ADDRESS");
        assets = previewMint(veSushiAmount);
        asset.safeTransferFrom(msg.sender, address(this), assets);
        _mint(receiver, veSushiAmount);
        _moveDelegateVotes(address(0), _actualDelegate(receiver), veSushiAmount);
    }

    function withdrawSushi(
        uint256 sushiAmount,
        address receiver,
        address owner
    ) external nonReentrant returns (uint256 shares) {
        require(receiver != address(0), "ZERO_ADDRESS");
        shares = previewWithdraw(sushiAmount);
        _withdraw(msg.sender, receiver, owner, sushiAmount, shares);
        _moveDelegateVotes(_actualDelegate(owner), address(0), shares);
    }

    function redeemVeSushi(
        uint256 veSushiAmount,
        address receiver,
        address owner
    ) external nonReentrant returns (uint256 assets) {
        require(receiver != address(0), "ZERO_ADDRESS");
        assets = previewRedeem(veSushiAmount);
        _redeem(msg.sender, receiver, owner, veSushiAmount, assets);
        _moveDelegateVotes(_actualDelegate(owner), address(0), veSushiAmount);
    }

    // ---------- ERC20 Overrides ----------
    function transfer(address to, uint256 amount) public override returns (bool) {
        bool ok = super.transfer(to, amount);
        if (ok) {
            _moveDelegateVotes(_actualDelegate(msg.sender), _actualDelegate(to), amount);
        }
        return ok;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public override returns (bool) {
        bool ok = super.transferFrom(from, to, amount);
        if (ok) {
            _moveDelegateVotes(_actualDelegate(from), _actualDelegate(to), amount);
        }
        return ok;
    }

    // ---------- Delegation ----------
    function delegates(address delegator) public view returns (address) {
        address d = _delegates[delegator];
        return d == address(0) ? delegator : d;
    }

    function delegate(address delegatee) external {
        address delegator = msg.sender;
        address currentDelegate = delegates(delegator);
        address newDelegate = delegatee == address(0) ? delegator : delegatee;

        if (newDelegate == currentDelegate) {
            return;
        }

        // store zero for self-delegation to keep default behavior
        _delegates[delegator] = (newDelegate == delegator) ? address(0) : newDelegate;

        emit DelegateChanged(delegator, currentDelegate, newDelegate);

        uint256 delegatorBalance = balanceOf(delegator);
        _moveDelegateVotes(currentDelegate, newDelegate, delegatorBalance);
    }

    function getCurrentVotes(address account) external view returns (uint256) {
        uint256 n = numCheckpoints[account];
        if (n == 0) return 0;
        return uint256(checkpoints[account][n - 1].votes);
    }

    function getPriorVotes(address account, uint256 timestamp) external view returns (uint256) {
        require(timestamp < block.timestamp, "NOT_DETERMINED");

        uint256 n = numCheckpoints[account];
        if (n == 0) return 0;

        // Binary search
        uint256 low = 0;
        uint256 high = n - 1;
        while (low < high) {
            uint256 mid = (low + high + 1) / 2;
            if (checkpoints[account][mid].fromTimestamp <= timestamp) {
                low = mid;
            } else {
                high = mid - 1;
            }
        }

        if (checkpoints[account][low].fromTimestamp > timestamp) {
            return 0;
        }
        return uint256(checkpoints[account][low].votes);
    }

    // ---------- Internal Helpers ----------
    function _actualDelegate(address delegator) internal view returns (address) {
        address d = _delegates[delegator];
        return d == address(0) ? delegator : d;
    }

    function _moveDelegateVotes(
        address src,
        address dst,
        uint256 amount
    ) internal {
        if (src == dst || amount == 0) {
            return;
        }

        if (src != address(0)) {
            _writeCheckpoint(src, false, amount);
        }
        if (dst != address(0)) {
            _writeCheckpoint(dst, true, amount);
        }
    }

    function _writeCheckpoint(
        address delegatee,
        bool increase,
        uint256 amount
    ) internal {
        uint256 n = numCheckpoints[delegatee];
        uint256 oldVotes = 0;
        uint256 newVotes;

        if (n > 0) {
            oldVotes = uint256(checkpoints[delegatee][n - 1].votes);
        }

        if (increase) {
            newVotes = oldVotes + amount;
        } else {
            require(oldVotes >= amount, "UNDERFLOW_VOTES");
            newVotes = oldVotes - amount;
        }

        uint64 blockTs = block.timestamp.toUint64();

        if (n > 0 && checkpoints[delegatee][n - 1].fromTimestamp == blockTs) {
            // overwrite same‑timestamp checkpoint
            checkpoints[delegatee][n - 1].votes = newVotes.toUint192();
        } else {
            checkpoints[delegatee][n] = Checkpoint({
                fromTimestamp: blockTs,
                votes: newVotes.toUint192()
            });
            numCheckpoints[delegatee] = n + 1;
        }

        emit DelegateVotesChanged(delegatee, oldVotes, newVotes);
    }
}
