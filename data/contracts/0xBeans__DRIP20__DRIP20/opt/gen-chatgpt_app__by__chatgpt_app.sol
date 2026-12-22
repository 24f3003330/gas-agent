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

    mapping(address => uint256) private _balance;
    mapping(address => uint256) private _accrualStartBlock;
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
        _currEmissionBlockNum = block.number;
    }

    function approve(address spender, uint256 amount) public virtual returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        uint256 startBlock = _accrualStartBlock[from];
        uint256 fromBalance = _balance[from];
        if (startBlock != 0) {
            fromBalance += (block.number - startBlock) * emissionRatePerBlock;
        }

        _balance[from] = fromBalance - amount;
        unchecked {
            _balance[to] += amount;
        }

        if (startBlock != 0) {
            _accrualStartBlock[from] = block.number;
        }

        emit Transfer(from, to, amount);
    }

    function transfer(address to, uint256 amount) public virtual returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) public virtual returns (bool) {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        uint256 currentAllowance = allowance[from][msg.sender];
        if (currentAllowance != type(uint256).max) {
            allowance[from][msg.sender] = currentAllowance - amount;
        }

        _transfer(from, to, amount);
        return true;
    }

    function balanceOf(address addr) public view returns (uint256) {
        uint256 balance = _balance[addr];
        uint256 startBlock = _accrualStartBlock[addr];
        if (startBlock != 0) {
            balance += (block.number - startBlock) * emissionRatePerBlock;
        }
        return balance;
    }

    function totalSupply() public view returns (uint256) {
        return
            _currAccrued
                + (block.number - _currEmissionBlockNum) * emissionRatePerBlock * _currNumAccruers;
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
        if (_accrualStartBlock[addr] == 0) revert UserNotAccruing();

        _balance[addr] = balanceOf(addr);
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
        _currAccrued = totalSupply();
        _currEmissionBlockNum = block.number;

        uint256 startBlock = _accrualStartBlock[from];
        uint256 fromBalance = _balance[from];
        if (startBlock != 0) {
            fromBalance += (block.number - startBlock) * emissionRatePerBlock;
        }
        _balance[from] = fromBalance - amount;

        unchecked {
            _currAccrued -= amount;
        }

        if (startBlock != 0) {
            _accrualStartBlock[from] = block.number;
        }

        emit Transfer(from, address(0), amount);
    }
}
