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

    mapping(address => mapping(uint256 => Checkpoint)) public checkpoints;
    mapping(address => uint256) public numCheckpoints;

    mapping(address => address) internal _delegates;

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

    function totalAssets() public view override returns (uint256) {
        return asset.balanceOf(address(this));
    }

    function depositSushi(uint256 sushiAmount, address receiver) external nonReentrant returns (uint256 shares) {
        require(receiver != address(0), "INVALID_RECEIVER");
        shares = previewDeposit(sushiAmount);
        asset.safeTransferFrom(msg.sender, address(this), sushiAmount);
        _mint(receiver, shares);
        _moveDelegates(address(0), delegates(receiver), shares.safeCastTo192());
        return shares;
    }

    function mintVeSushi(uint256 veSushiAmount, address receiver) external nonReentrant returns (uint256 assets) {
        require(receiver != address(0), "INVALID_RECEIVER");
        assets = previewMint(veSushiAmount);
        asset.safeTransferFrom(msg.sender, address(this), assets);
        _mint(receiver, veSushiAmount);
        _moveDelegates(address(0), delegates(receiver), veSushiAmount.safeCastTo192());
        return assets;
    }

    function withdrawSushi(uint256 sushiAmount, address receiver, address owner) external nonReentrant returns (uint256 shares) {
        require(receiver != address(0), "INVALID_RECEIVER");
        shares = previewWithdraw(sushiAmount);
        if (msg.sender != owner) {
            uint256 allowed = allowance[owner][msg.sender];
            if (allowed != type(uint256).max) {
                allowance[owner][msg.sender] = allowed - shares;
            }
        }
        _burn(owner, shares);
        _moveDelegates(delegates(owner), address(0), shares.safeCastTo192());
        asset.safeTransfer(receiver, sushiAmount);
        return shares;
    }

    function redeemVeSushi(uint256 veSushiAmount, address receiver, address owner) external nonReentrant returns (uint256 assets) {
        require(receiver != address(0), "INVALID_RECEIVER");
        assets = previewRedeem(veSushiAmount);
        if (msg.sender != owner) {
            uint256 allowed = allowance[owner][msg.sender];
            if (allowed != type(uint256).max) {
                allowance[owner][msg.sender] = allowed - veSushiAmount;
            }
        }
        _burn(owner, veSushiAmount);
        _moveDelegates(delegates(owner), address(0), veSushiAmount.safeCastTo192());
        asset.safeTransfer(receiver, assets);
        return assets;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(to != address(0), "INVALID_RECIPIENT");
        _transfer(msg.sender, to, amount);
        _moveDelegates(delegates(msg.sender), delegates(to), amount.safeCastTo192());
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        require(to != address(0), "INVALID_RECIPIENT");
        _spendAllowance(from, msg.sender, amount);
        _transfer(from, to, amount);
        _moveDelegates(delegates(from), delegates(to), amount.safeCastTo192());
        return true;
    }

    function delegates(address delegator) public view returns (address) {
        address currentDelegate = _delegates[delegator];
        if (currentDelegate == address(0)) {
            return delegator;
        }
        return currentDelegate;
    }

    function delegate(address delegatee) external {
        if (delegatee == address(0)) {
            delegatee = msg.sender;
        }
        address currentDelegate = delegates(msg.sender);
        _delegates[msg.sender] = delegatee;
        
        emit DelegateChanged(msg.sender, currentDelegate, delegatee);

        uint256 balance = balanceOf[msg.sender];
        _moveDelegates(currentDelegate, delegatee, balance.safeCastTo192());
    }

    function getCurrentVotes(address account) external view returns (uint256) {
        uint256 nCheckpoints = numCheckpoints[account];
        if (nCheckpoints == 0) {
            return 0;
        }
        return checkpoints[account][nCheckpoints - 1].votes;
    }

    function getPriorVotes(address account, uint256 timestamp) external view returns (uint256) {
        require(timestamp < block.timestamp, "NOT_DETERMINED");
        
        uint256 nCheckpoints = numCheckpoints[account];
        if (nCheckpoints == 0) {
            return 0;
        }

        if (checkpoints[account][nCheckpoints - 1].fromTimestamp <= timestamp) {
            return checkpoints[account][nCheckpoints - 1].votes;
        }

        if (checkpoints[account][0].fromTimestamp > timestamp) {
            return 0;
        }

        uint256 lower = 0;
        uint256 upper = nCheckpoints - 1;
        while (upper > lower) {
            uint256 center = upper - (upper - lower) / 2;
            Checkpoint memory cp = checkpoints[account][center];
            if (cp.fromTimestamp == timestamp) {
                return cp.votes;
            } else if (cp.fromTimestamp < timestamp) {
                lower = center;
            } else {
                upper = center - 1;
            }
        }
        return checkpoints[account][lower].votes;
    }

    function _moveDelegates(address srcRep, address dstRep, uint192 amount) internal {
        if (srcRep != dstRep && amount > 0) {
            if (srcRep != address(0)) {
                uint256 srcRepNum = numCheckpoints[srcRep];
                uint256 srcRepOldVotes = srcRepNum > 0 ? checkpoints[srcRep][srcRepNum - 1].votes : 0;
                uint256 srcRepNewVotes = srcRepOldVotes - amount;
                _writeCheckpoint(srcRep, srcRepNum, srcRepOldVotes.safeCastTo192(), srcRepNewVotes.safeCastTo192());
            }

            if (dstRep != address(0)) {
                uint256 dstRepNum = numCheckpoints[dstRep];
                uint256 dstRepOldVotes = dstRepNum > 0 ? checkpoints[dstRep][dstRepNum - 1].votes : 0;
                uint256 dstRepNewVotes = dstRepOldVotes + amount;
                _writeCheckpoint(dstRep, dstRepNum, dstRepOldVotes.safeCastTo192(), dstRepNewVotes.safeCastTo192());
            }
        }
    }

    function _writeCheckpoint(address delegatee, uint256 nCheckpoints, uint192 oldVotes, uint192 newVotes) internal {
        uint64 time = block.timestamp.safeCastTo64();
        if (nCheckpoints > 0 && checkpoints[delegatee][nCheckpoints - 1].fromTimestamp == time) {
            checkpoints[delegatee][nCheckpoints - 1].votes = newVotes;
        } else {
            checkpoints[delegatee][nCheckpoints] = Checkpoint(time, newVotes);
            numCheckpoints[delegatee] = nCheckpoints + 1;
        }
        emit DelegateVotesChanged(delegatee, oldVotes, newVotes);
    }
}
