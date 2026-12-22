pragma solidity ^0.8.13;

import {ERC20, SafeTransferLib, ERC4626} from "@solmate/mixins/ERC4626.sol";
import {ReentrancyGuard} from "@solmate/utils/ReentrancyGuard.sol";
import {SafeCastLib} from "@solmate/utils/SafeCastLib.sol";

/// @title Vote-escrowed SUSHI
/// @notice ERC4626 vault over SUSHI whose shares carry delegatable, timestamp-checkpointed voting power.
/// @dev Voting power is updated in `_mint`, `_burn`, `transfer` and `transferFrom`, so it stays in sync
/// with balances on every path, including the inherited ERC4626 `deposit`, `mint`, `withdraw` and `redeem`.
contract VeSUSHI is ERC4626, ReentrancyGuard {
    using SafeCastLib for uint256;
    using SafeTransferLib for ERC20;

    event VeSushiDeployed(ERC20 indexed sushi, address veSUSHI);
    event DelegateChanged(address indexed delegator, address indexed fromDelegate, address indexed toDelegate);
    event DelegateVotesChanged(address indexed delegate, uint256 previousBalance, uint256 newBalance);

    /// @dev A zero entry means the account delegates to itself.
    mapping(address => address) private _delegates;

    mapping(address => mapping(uint256 => Checkpoint)) public checkpoints;
    mapping(address => uint256) public numCheckpoints;

    struct Checkpoint {
        uint64 fromTimestamp;
        uint192 votes;
    }

    constructor(ERC20 _sushi)
        ERC4626(
            _sushi,
            string(abi.encodePacked("Vote-escrowed ", _sushi.name())),
            string(abi.encodePacked("ve", _sushi.symbol()))
        )
    {
        emit VeSushiDeployed(_sushi, address(this));
    }

    /*//////////////////////////////////////////////////////////////
                              VAULT LOGIC
    //////////////////////////////////////////////////////////////*/

    function totalAssets() public view override returns (uint256) {
        return asset.balanceOf(address(this));
    }

    function depositSushi(uint256 sushiAmount, address receiver) external nonReentrant returns (uint256 shares) {
        shares = deposit(sushiAmount, receiver);
    }

    function mintVeSushi(uint256 veSushiAmount, address receiver) external nonReentrant returns (uint256 assets) {
        assets = mint(veSushiAmount, receiver);
    }

    function withdrawSushi(
        uint256 sushiAmount,
        address receiver,
        address owner
    ) external nonReentrant returns (uint256 shares) {
        require(receiver != address(0), "INVALID_RECEIVER");
        shares = withdraw(sushiAmount, receiver, owner);
    }

    function redeemVeSushi(
        uint256 veSushiAmount,
        address receiver,
        address owner
    ) external nonReentrant returns (uint256 assets) {
        require(receiver != address(0), "INVALID_RECEIVER");
        assets = redeem(veSushiAmount, receiver, owner);
    }

    /*//////////////////////////////////////////////////////////////
                              SHARE LOGIC
    //////////////////////////////////////////////////////////////*/

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(to != address(0), "INVALID_RECEIVER");
        super.transfer(to, amount);
        _moveDelegates(delegates(msg.sender), delegates(to), amount);
        return true;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public override returns (bool) {
        require(to != address(0), "INVALID_RECEIVER");
        super.transferFrom(from, to, amount);
        _moveDelegates(delegates(from), delegates(to), amount);
        return true;
    }

    function _mint(address to, uint256 amount) internal override {
        require(to != address(0), "INVALID_RECEIVER");
        super._mint(to, amount);
        _moveDelegates(address(0), delegates(to), amount);
    }

    function _burn(address from, uint256 amount) internal override {
        super._burn(from, amount);
        _moveDelegates(delegates(from), address(0), amount);
    }

    /*//////////////////////////////////////////////////////////////
                            DELEGATION LOGIC
    //////////////////////////////////////////////////////////////*/

    function delegates(address delegator) public view returns (address) {
        address delegatee = _delegates[delegator];
        return delegatee == address(0) ? delegator : delegatee;
    }

    function delegate(address delegatee) external {
        // Delegating to the zero address resets the delegation to the caller.
        if (delegatee == address(0)) delegatee = msg.sender;

        address currentDelegate = delegates(msg.sender);
        if (delegatee == currentDelegate) return;

        _delegates[msg.sender] = delegatee;
        emit DelegateChanged(msg.sender, currentDelegate, delegatee);

        _moveDelegates(currentDelegate, delegatee, balanceOf[msg.sender]);
    }

    function getCurrentVotes(address account) external view returns (uint256) {
        uint256 count = numCheckpoints[account];
        return count == 0 ? 0 : checkpoints[account][count - 1].votes;
    }

    function getPriorVotes(address account, uint256 timestamp) external view returns (uint256) {
        require(timestamp < block.timestamp, "NOT_DETERMINED");

        // Binary search for the number of checkpoints at or before `timestamp`.
        uint256 low = 0;
        uint256 high = numCheckpoints[account];
        while (low < high) {
            uint256 mid = low + (high - low) / 2;
            if (checkpoints[account][mid].fromTimestamp <= timestamp) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }

        return low == 0 ? 0 : checkpoints[account][low - 1].votes;
    }

    /// @dev The zero address stands for "no delegate" (the other side of a mint or burn).
    function _moveDelegates(
        address from,
        address to,
        uint256 amount
    ) private {
        if (from == to || amount == 0) return;

        if (from != address(0)) {
            uint256 count = numCheckpoints[from];
            uint256 oldVotes = count == 0 ? 0 : checkpoints[from][count - 1].votes;
            uint256 newVotes;
            // Cannot underflow: a delegate's votes include the balance being moved away.
            unchecked {
                newVotes = oldVotes - amount;
            }
            _writeCheckpoint(from, count, oldVotes, newVotes);
        }

        if (to != address(0)) {
            uint256 count = numCheckpoints[to];
            uint256 oldVotes = count == 0 ? 0 : checkpoints[to][count - 1].votes;
            uint256 newVotes;
            // Cannot overflow: a delegate's votes never exceed the total supply.
            unchecked {
                newVotes = oldVotes + amount;
            }
            _writeCheckpoint(to, count, oldVotes, newVotes);
        }
    }

    function _writeCheckpoint(
        address delegatee,
        uint256 count,
        uint256 oldVotes,
        uint256 newVotes
    ) private {
        uint64 timestamp = block.timestamp.safeCastTo64();

        // Multiple changes within the same block share a single checkpoint.
        if (count != 0 && checkpoints[delegatee][count - 1].fromTimestamp == timestamp) {
            checkpoints[delegatee][count - 1].votes = newVotes.safeCastTo192();
        } else {
            checkpoints[delegatee][count] = Checkpoint(timestamp, newVotes.safeCastTo192());
            numCheckpoints[delegatee] = count + 1;
        }

        emit DelegateVotesChanged(delegatee, oldVotes, newVotes);
    }
}
