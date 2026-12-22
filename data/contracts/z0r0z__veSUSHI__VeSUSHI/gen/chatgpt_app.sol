pragma solidity ^0.8.13;

import {ERC20, SafeTransferLib, ERC4626} from "@solmate/mixins/ERC4626.sol";
import {ReentrancyGuard} from "@solmate/utils/ReentrancyGuard.sol";
import {SafeCastLib} from "@solmate/utils/SafeCastLib.sol";

contract VeSUSHI is ERC4626, ReentrancyGuard {
    using SafeCastLib for uint256;
    using SafeTransferLib for ERC20;

    event VeSushiDeployed(ERC20 indexed sushi, address veSUSHI);
    event DelegateChanged(
        address indexed delegator,
        address indexed fromDelegate,
        address indexed toDelegate
    );
    event DelegateVotesChanged(
        address indexed delegate,
        uint256 previousBalance,
        uint256 newBalance
    );

    mapping(address => mapping(uint256 => Checkpoint)) public checkpoints;
    mapping(address => uint256) public numCheckpoints;

    struct Checkpoint {
        uint64 fromTimestamp;
        uint192 votes;
    }

    mapping(address => address) internal _delegates;

    constructor(ERC20 _sushi)
        ERC4626(
            _sushi,
            string(abi.encodePacked("Vote-escrowed ", _sushi.name())),
            string(abi.encodePacked("ve", _sushi.symbol()))
        )
    {
        emit VeSushiDeployed(_sushi, address(this));
    }

    function totalAssets() public view override returns (uint256) {
        return asset.balanceOf(address(this));
    }

    function depositSushi(uint256 sushiAmount, address receiver)
        external
        nonReentrant
        returns (uint256 shares)
    {
        shares = previewDeposit(sushiAmount);
        _deposit(msg.sender, receiver, sushiAmount, shares);
    }

    function mintVeSushi(uint256 veSushiAmount, address receiver)
        external
        nonReentrant
        returns (uint256 assets)
    {
        assets = previewMint(veSushiAmount);
        _deposit(msg.sender, receiver, assets, veSushiAmount);
    }

    function withdrawSushi(
        uint256 sushiAmount,
        address receiver,
        address owner
    ) external nonReentrant returns (uint256 shares) {
        shares = previewWithdraw(sushiAmount);
        _withdraw(msg.sender, receiver, owner, sushiAmount, shares);
    }

    function redeemVeSushi(
        uint256 veSushiAmount,
        address receiver,
        address owner
    ) external nonReentrant returns (uint256 assets) {
        assets = previewRedeem(veSushiAmount);
        _withdraw(msg.sender, receiver, owner, assets, veSushiAmount);
    }

    function transfer(address to, uint256 amount)
        public
        override
        returns (bool)
    {
        _transfer(msg.sender, to, amount);
        _moveDelegates(delegates(msg.sender), delegates(to), amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount)
        public
        override
        returns (bool)
    {
        _spendAllowance(from, msg.sender, amount);
        _transfer(from, to, amount);
        _moveDelegates(delegates(from), delegates(to), amount);
        return true;
    }

    function delegates(address delegator) public view returns (address) {
        address delegatee = _delegates[delegator];
        return delegatee == address(0) ? delegator : delegatee;
    }

    function delegate(address delegatee) external {
        address currentDelegate = delegates(msg.sender);
        _delegates[msg.sender] = delegatee;
        emit DelegateChanged(msg.sender, currentDelegate, delegatee);
        _moveDelegates(currentDelegate, delegates(msg.sender), balanceOf[msg.sender]);
    }

    function getCurrentVotes(address account) external view returns (uint256) {
        uint256 n = numCheckpoints[account];
        return n == 0 ? 0 : checkpoints[account][n - 1].votes;
    }

    function getPriorVotes(address account, uint256 timestamp)
        external
        view
        returns (uint256)
    {
        require(timestamp < block.timestamp, "NOT_DETERMINED");

        uint256 n = numCheckpoints[account];
        if (n == 0 || timestamp < checkpoints[account][0].fromTimestamp) {
            return 0;
        }

        uint256 low;
        uint256 high = n - 1;
        while (low < high) {
            uint256 mid = high - (high - low) / 2;
            if (checkpoints[account][mid].fromTimestamp <= timestamp) {
                low = mid;
            } else {
                high = mid - 1;
            }
        }

        return checkpoints[account][low].votes;
    }

    function _deposit(
        address caller,
        address receiver,
        uint256 assets,
        uint256 shares
    ) internal override {
        super._deposit(caller, receiver, assets, shares);
        _moveDelegates(address(0), delegates(receiver), shares);
    }

    function _withdraw(
        address caller,
        address receiver,
        address owner,
        uint256 assets,
        uint256 shares
    ) internal override {
        _moveDelegates(delegates(owner), address(0), shares);
        super._withdraw(caller, receiver, owner, assets, shares);
    }

    function _moveDelegates(
        address from,
        address to,
        uint256 amount
    ) internal {
        if (from == to || amount == 0) return;

        if (from != address(0)) {
            uint256 n = numCheckpoints[from];
            uint256 oldVotes = n == 0 ? 0 : checkpoints[from][n - 1].votes;
            _writeCheckpoint(from, n, oldVotes, oldVotes - amount);
        }

        if (to != address(0)) {
            uint256 n = numCheckpoints[to];
            uint256 oldVotes = n == 0 ? 0 : checkpoints[to][n - 1].votes;
            _writeCheckpoint(to, n, oldVotes, oldVotes + amount);
        }
    }

    function _writeCheckpoint(
        address delegatee,
        uint256 n,
        uint256 oldVotes,
        uint256 newVotes
    ) internal {
        uint64 timestamp = block.timestamp.toUint64();
        uint192 votes = newVotes.toUint192();

        if (
            n > 0 &&
            checkpoints[delegatee][n - 1].fromTimestamp == timestamp
        ) {
            checkpoints[delegatee][n - 1].votes = votes;
        } else {
            checkpoints[delegatee][n] = Checkpoint(timestamp, votes);
            numCheckpoints[delegatee] = n + 1;
        }

        emit DelegateVotesChanged(delegatee, oldVotes, newVotes);
    }
}
