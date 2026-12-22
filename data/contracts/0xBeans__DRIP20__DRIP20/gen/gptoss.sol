pragma solidity ^0.8.0;

abstract contract DRIP20 {
    // ----- Errors -----
    error UserNotAccruing();
    error UserAlreadyAccruing();
    error ERC20_TransferToZeroAddress();

    // ----- Events -----
    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    // ----- Public State Variables (getters) -----
    string public name;
    string public symbol;
    uint8 public immutable decimals;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public immutable emissionRatePerBlock;

    // ----- Private State -----
    mapping(address => uint256) private _balance;               // base balance (without accrued)
    mapping(address => uint256) private _accrualStartBlock;    // 0 = not accruing
    uint256 private _currAccrued;                               // settled total supply
    uint256 private _currEmissionBlockNum;                      // block number of last accounting
    uint256 private _currNumAccruers;                           // number of active accrual addresses

    // ----- Constructor -----
    constructor(
        string memory _name,
        string memory _symbol,
        uint8 _decimals,
        uint256 _emissionRatePerBlock
    ) {
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
        emissionRatePerBlock = _emissionRatePerBlock;
        // initialise accounting variables
        _currAccrued = 0;
        _currEmissionBlockNum = block.number;
        _currNumAccruers = 0;
    }

    // ----- ERC20 Standard Functions -----
    function approve(address spender, uint256 amount) public virtual returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) public virtual returns (bool) {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) public virtual returns (bool) {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount; // underflow reverts automatically
        }

        _transfer(from, to, amount);
        return true;
    }

    function balanceOf(address addr) public view returns (uint256) {
        uint256 base = _balance[addr];
        uint256 start = _accrualStartBlock[addr];
        if (start == 0) {
            return base;
        } else {
            uint256 accrued = (block.number - start) * emissionRatePerBlock;
            return base + accrued;
        }
    }

    function totalSupply() public view returns (uint256) {
        uint256 pending = (block.number - _currEmissionBlockNum) * emissionRatePerBlock * _currNumAccruers;
        return _currAccrued + pending;
    }

    // ----- Internal Mechanics -----
    function _transfer(address from, address to, uint256 amount) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        // compute effective balance of sender
        uint256 fromEffective = balanceOf(from);
        require(fromEffective >= amount, "ERC20: transfer amount exceeds balance");

        // settle sender's accrued tokens into base balance and deduct amount
        uint256 newBaseFrom = fromEffective - amount;
        _balance[from] = newBaseFrom;

        // reset accrual timer if sender was accruing
        if (_accrualStartBlock[from] != 0) {
            _accrualStartBlock[from] = block.number;
        }

        // increase recipient's base balance (no accrual settlement needed)
        unchecked {
            _balance[to] += amount;
        }

        emit Transfer(from, to, amount);
    }

    function _startDripping(address addr) internal virtual {
        if (_accrualStartBlock[addr] != 0) revert UserAlreadyAccruing();

        // settle global accounting first
        _currAccrued = totalSupply();
        _currEmissionBlockNum = block.number;

        unchecked {
            _currNumAccruers += 1;
        }

        _accrualStartBlock[addr] = block.number;

        emit Transfer(address(0), addr, 0);
    }

    function _stopDripping(address addr) internal virtual {
        if (_accrualStartBlock[addr] == 0) revert UserNotAccruing();

        // settle this address's accrued tokens into base balance
        _balance[addr] = balanceOf(addr);

        // update global accounting
        _currAccrued = totalSupply();
        _currEmissionBlockNum = block.number;

        unchecked {
            _currNumAccruers -= 1;
        }

        _accrualStartBlock[addr] = 0;
    }

    function _mint(address to, uint256 amount) internal virtual {
        unchecked {
            _currAccrued += amount;
            _balance[to] += amount;
        }
        emit Transfer(address(0), to, amount);
    }

    function _burn(address from, uint256 amount) internal virtual {
        // settle global accounting before burning
        _currAccrued = totalSupply();
        _currEmissionBlockNum = block.number;

        uint256 fromEffective = balanceOf(from);
        require(fromEffective >= amount, "ERC20: burn amount exceeds balance");

        // settle accrued tokens and deduct amount
        uint256 newBaseFrom = fromEffective - amount;
        _balance[from] = newBaseFrom;

        unchecked {
            _currAccrued -= amount;
        }

        // reset accrual timer if needed
        if (_accrualStartBlock[from] != 0) {
            _accrualStartBlock[from] = block.number;
        }

        emit Transfer(from, address(0), amount);
    }
}
