pragma solidity ^0.8.0;

abstract contract DRIP20 {
    error UserNotAccruing();
    error UserAlreadyAccruing();
    error ERC20_TransferToZeroAddress();

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    string public name;
    string public symbol;
    uint8 public immutable decimals;

    mapping(address => mapping(address => uint256)) public allowance;

    uint256 public immutable emissionRatePerBlock;

    /// @dev Settled balances, excluding drips still accruing.
    mapping(address => uint256) private _balance;
    /// @dev Block at which an address started (or last settled) accruing; zero if not accruing.
    mapping(address => uint256) private _accrualStartBlock;

    /// @dev Total supply as of `_currEmissionBlockNum`.
    uint256 private _currAccrued;
    uint256 private _currEmissionBlockNum;
    uint256 private _currNumAccruers;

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
    }

    function approve(address spender, uint256 amount) public virtual returns (bool) {
        allowance[msg.sender][spender] = amount;

        emit Approval(msg.sender, spender, amount);

        return true;
    }

    function _transfer(
        address from,
        address to,
        uint256 amount
    ) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        // Settles any accrued drip into the sender's base balance.
        uint256 startBlock = _accrualStartBlock[from];
        uint256 fromBalance = _balance[from];

        if (startBlock != 0) {
            uint256 elapsed;
            unchecked {
                // A start block is never in the future.
                elapsed = block.number - startBlock;
            }
            fromBalance += elapsed * emissionRatePerBlock;
            // No external calls occur, so writing this before the balances is unobservable.
            _accrualStartBlock[from] = block.number;
        }

        _balance[from] = fromBalance - amount;

        unchecked {
            _balance[to] += amount;
        }

        emit Transfer(from, to, amount);
    }

    function transfer(address to, uint256 amount) public virtual returns (bool) {
        _transfer(msg.sender, to, amount);

        return true;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public virtual returns (bool) {
        mapping(address => uint256) storage fromAllowance = allowance[from];
        uint256 allowed = fromAllowance[msg.sender];

        if (allowed != type(uint256).max) {
            fromAllowance[msg.sender] = allowed - amount;
        }

        _transfer(from, to, amount);

        return true;
    }

    function balanceOf(address addr) public view returns (uint256) {
        uint256 startBlock = _accrualStartBlock[addr];

        if (startBlock == 0) {
            return _balance[addr];
        }

        uint256 elapsed;
        unchecked {
            elapsed = block.number - startBlock;
        }

        return _balance[addr] + elapsed * emissionRatePerBlock;
    }

    function totalSupply() public view returns (uint256) {
        uint256 elapsed;
        unchecked {
            // The last emission block is never in the future.
            elapsed = block.number - _currEmissionBlockNum;
        }

        return _currAccrued + elapsed * emissionRatePerBlock * _currNumAccruers;
    }

    function _startDripping(address addr) internal virtual {
        if (_accrualStartBlock[addr] != 0) revert UserAlreadyAccruing();

        _currAccrued = totalSupply();
        _currEmissionBlockNum = block.number;

        unchecked {
            _currNumAccruers++;
        }

        _accrualStartBlock[addr] = block.number;

        emit Transfer(address(0), addr, 0);
    }

    function _stopDripping(address addr) internal virtual {
        uint256 startBlock = _accrualStartBlock[addr];
        if (startBlock == 0) revert UserNotAccruing();

        uint256 elapsed;
        unchecked {
            elapsed = block.number - startBlock;
        }
        _balance[addr] += elapsed * emissionRatePerBlock;

        _currAccrued = totalSupply();
        _currEmissionBlockNum = block.number;
        _currNumAccruers--;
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
        uint256 supply = totalSupply();
        _currEmissionBlockNum = block.number;

        uint256 startBlock = _accrualStartBlock[from];
        uint256 fromBalance = _balance[from];

        if (startBlock != 0) {
            uint256 elapsed;
            unchecked {
                elapsed = block.number - startBlock;
            }
            fromBalance += elapsed * emissionRatePerBlock;
            _accrualStartBlock[from] = block.number;
        }

        _balance[from] = fromBalance - amount;

        unchecked {
            _currAccrued = supply - amount;
        }

        emit Transfer(from, address(0), amount);
    }
}
