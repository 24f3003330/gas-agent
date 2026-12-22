pragma solidity ^0.8.13;
import {ERC20, SafeTransferLib, ERC4626} from "@solmate/mixins/ERC4626.sol";
import {ReentrancyGuard} from "@solmate/utils/ReentrancyGuard.sol";
import {SafeCastLib} from "@solmate/utils/SafeCastLib.sol";

contract VeSUSHI is ERC4626, ReentrancyGuard {
    using SafeCastLib for uint256;
    using SafeTransferLib for ERC20;

    event VeSushiDeployed(ERC20 indexed sushi, address veSUSHI);
    event DelegateChanged(address indexed delegator, address indexed fromDelegate, address indexed toDelegate);
    event DelegateVotesChanged(address indexed delegate, uint256 previousBalance, uint256 newBalance);

    struct Checkpoint {
        uint64 fromTimestamp;
        uint192 votes;
    }

    /// @dev delegator => explicitly set delegate (address(0) means "not set", i.e. self-delegated)
    mapping(address => address) internal _delegates;

    /// @dev delegate => checkpoint index => checkpoint
    mapping(address => mapping(uint256 => Checkpoint)) public checkpoints;

    /// @dev delegate => number of checkpoints recorded
    mapping(address => uint256) public numCheckpoints;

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
                              ERC4626 LOGIC
    //////////////////////////////////////////////////////////////*/

    function totalAssets() public view override returns (uint256) {
        return asset.balanceOf(address(this));
    }

    function depositSushi(uint256 sushiAmount, address receiver)
        external
        nonReentrant
        returns (uint256 shares)
    {
        require(receiver != address(0), "ZERO_ADDRESS");

        asset.safeTransferFrom(msg.sender, address(this), sushiAmount);

        shares = sushiAmount;
        _mint(receiver, shares);

        emit Deposit(msg.sender, receiver, sushiAmount, shares);
    }

    function mintVeSushi(uint256 veSushiAmount, address receiver)
        external
        nonReentrant
        returns (uint256 assets)
    {
        require(receiver != address(0), "ZERO_ADDRESS");

        assets = veSushiAmount;

        asset.safeTransferFrom(msg.sender, address(this), assets);
        _mint(receiver, veSushiAmount);

        emit Deposit(msg.sender, receiver, assets, veSushiAmount);
    }

    function withdrawSushi(uint256 sushiAmount, address receiver, address owner)
        external
        nonReentrant
        returns (uint256 shares)
    {
        shares = _withdrawVe(sushiAmount, receiver, owner);
    }

    function redeemVeSushi(uint256 veSushiAmount, address receiver, address owner)
        external
        nonReentrant
        returns (uint256 assets)
    {
        assets = _withdrawVe(veSushiAmount, receiver, owner);
    }

    /// @dev Shared 1:1 withdrawal path: burns `amount` veSUSHI from `owner` and sends `amount` SUSHI to `receiver`.
    function _withdrawVe(uint256 amount, address receiver, address owner) internal returns (uint256) {
        require(receiver != address(0), "ZERO_ADDRESS");

        if (msg.sender != owner) {
            uint256 allowed = allowance[owner][msg.sender];
            if (allowed != type(uint256).max) {
                allowance[owner][msg.sender] = allowed - amount;
            }
        }

        _burn(owner, amount);

        emit Withdraw(msg.sender, receiver, owner, amount, amount);

        asset.safeTransfer(receiver, amount);

        return amount;
    }

    /*//////////////////////////////////////////////////////////////
                              ERC20 OVERRIDES
    //////////////////////////////////////////////////////////////*/

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(to != address(0), "ZERO_ADDRESS");

        _moveDelegates(delegates(msg.sender), delegates(to), amount);

        return super.transfer(to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        require(to != address(0), "ZERO_ADDRESS");

        _moveDelegates(delegates(from), delegates(to), amount);

        return super.transferFrom(from, to, amount);
    }

    function _mint(address to, uint256 amount) internal override {
        super._mint(to, amount);

        _moveDelegates(address(0), delegates(to), amount);
    }

    function _burn(address from, uint256 amount) internal override {
        super._burn(from, amount);

        _moveDelegates(delegates(from), address(0), amount);
    }

    /*//////////////////////////////////////////////////////////////
                              GOVERNANCE
    //////////////////////////////////////////////////////////////*/

    function delegates(address delegator) public view returns (address) {
        address current = _delegates[delegator];
        return current == address(0) ? delegator : current;
    }

    function delegate(address delegatee) external {
        if (delegatee == address(0)) delegatee = msg.sender;

        address current = delegates(msg.sender);
        if (delegatee == current) return;

        _delegates[msg.sender] = delegatee;

        emit DelegateChanged(msg.sender, current, delegatee);

        _moveDelegates(current, delegatee, balanceOf[msg.sender]);
    }

    function getCurrentVotes(address account) external view returns (uint256) {
        return _currentVotes(account);
    }

    function getPriorVotes(address account, uint256 timestamp) external view returns (uint256) {
        require(timestamp < block.timestamp, "NOT_DETERMINED");

        uint256 nCheckpoints = numCheckpoints[account];
        if (nCheckpoints == 0) return 0;

        mapping(uint256 => Checkpoint) storage cps = checkpoints[account];

        // Binary search for the number of checkpoints with fromTimestamp <= timestamp.
        uint256 low = 0;
        uint256 high = nCheckpoints;
        while (low < high) {
            uint256 mid = (low + high) / 2;
            if (cps[mid].fromTimestamp <= timestamp) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }

        if (low == 0) return 0;
        return cps[low - 1].votes;
    }

    /*//////////////////////////////////////////////////////////////
                              INTERNAL HELPERS
    //////////////////////////////////////////////////////////////*/

    function _currentVotes(address account) internal view returns (uint256) {
        uint256 nCheckpoints = numCheckpoints[account];
        return nCheckpoints == 0 ? 0 : checkpoints[account][nCheckpoints - 1].votes;
    }

    /// @dev Moves `amount` votes from `srcRep` to `dstRep`. address(0) denotes "no representative" (mint/burn).
    function _moveDelegates(address srcRep, address dstRep, uint256 amount) internal {
        if (srcRep == dstRep || amount == 0) return;

        if (srcRep != address(0)) {
            uint256 oldVotes = _currentVotes(srcRep);
            _writeCheckpoint(srcRep, oldVotes, oldVotes - amount);
        }

        if (dstRep != address(0)) {
            uint256 oldVotes = _currentVotes(dstRep);
            _writeCheckpoint(dstRep, oldVotes, oldVotes + amount);
        }
    }

    function _writeCheckpoint(address delegatee, uint256 oldVotes, uint256 newVotes) internal {
        uint256 nCheckpoints = numCheckpoints[delegatee];

        if (nCheckpoints > 0 && checkpoints[delegatee][nCheckpoints - 1].fromTimestamp == block.timestamp) {
            checkpoints[delegatee][nCheckpoints - 1].votes = newVotes.toUint192();
        } else {
            checkpoints[delegatee][nCheckpoints] = Checkpoint({
                fromTimestamp: block.timestamp.toUint64(),
                votes: newVotes.toUint192()
            });
            numCheckpoints[delegatee] = nCheckpoints + 1;
        }

        emit DelegateVotesChanged(delegatee, oldVotes, newVotes);
    }
}
