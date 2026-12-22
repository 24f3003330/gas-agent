pragma solidity ^0.8.0;

abstract contract GIGADRIP20 {
    error UserNotAccruing();
    error ERC20_TransferToZeroAddress();

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    string public name;
    string public symbol;
    uint8 public immutable decimals;

    mapping(address => mapping(address => uint256)) public allowance;

    struct Accruer {
        uint256 balance;
        uint128 accrualStartBlock;
        uint128 multiplier;
    }

    uint256 public immutable emissionRatePerBlock;

    mapping(address => Accruer) internal accruers;

    uint256 internal _currAccrued;
    uint128 internal _currEmissionBlockNum;
    uint128 internal _currEmissionMultiple;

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
        _currEmissionBlockNum = uint128(block.number);
    }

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
        
        uint256 currentAllowance = allowance[from][msg.sender];
        if (currentAllowance != type(uint256).max) {
            allowance[from][msg.sender] = currentAllowance - amount;
        }

        _transfer(from, to, amount);
        return true;
    }

    function balanceOf(address addr) public view returns (uint256) {
        Accruer memory acc = accruers[addr];
        if (acc.accrualStartBlock == 0) {
            return acc.balance;
        }
        uint256 blocks;
        unchecked {
            blocks = block.number - acc.accrualStartBlock;
        }
        return blocks * emissionRatePerBlock * acc.multiplier + acc.balance;
    }

    function totalSupply() public view returns (uint256) {
        uint256 blocks;
        unchecked {
            blocks = block.number - _currEmissionBlockNum;
        }
        return _currAccrued + blocks * emissionRatePerBlock * _currEmissionMultiple;
    }

    function _transfer(address from, address to, uint256 amount) internal virtual {
        uint256 fromBalance = balanceOf(from);
        
        Accruer storage accFrom = accruers[from];
        accFrom.balance = fromBalance - amount;
        uint128 currentBlock = uint128(block.number);
        if (accFrom.accrualStartBlock != 0) {
            accFrom.accrualStartBlock = currentBlock;
        }

        unchecked {
            accruers[to].balance += amount;
        }

        emit Transfer(from, to, amount);
    }

    function _startDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage acc = accruers[addr];
        if (acc.accrualStartBlock != 0) {
            acc.balance = balanceOf(addr);
        } else {
            emit Transfer(address(0), addr, 0);
        }

        _currAccrued = totalSupply();
        uint128 currentBlock = uint128(block.number);
        _currEmissionBlockNum = currentBlock;

        acc.accrualStartBlock = currentBlock;

        unchecked {
            _currEmissionMultiple += multiplier;
            acc.multiplier += multiplier;
        }
    }

    function _stopDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage acc = accruers[addr];
        if (acc.accrualStartBlock == 0) revert UserNotAccruing();

        acc.balance = balanceOf(addr);
        _currAccrued = totalSupply();
        uint128 currentBlock = uint128(block.number);
        _currEmissionBlockNum = currentBlock;

        _currEmissionMultiple -= multiplier;
        acc.multiplier -= multiplier;

        if (acc.multiplier == 0) {
            acc.accrualStartBlock = 0;
        } else {
            acc.accrualStartBlock = currentBlock;
        }
    }

    function _mint(address to, uint256 amount) internal virtual {
        unchecked {
            _currAccrued += amount;
            accruers[to].balance += amount;
        }
        emit Transfer(address(0), to, amount);
    }

    function _burn(address from, uint256 amount) internal virtual {
        _currAccrued = totalSupply();
        uint128 currentBlock = uint128(block.number);
        _currEmissionBlockNum = currentBlock;

        uint256 fromBalance = balanceOf(from);
        Accruer storage accFrom = accruers[from];
        accFrom.balance = fromBalance - amount;

        unchecked {
            _currAccrued -= amount;
        }

        if (accFrom.accrualStartBlock != 0) {
            accFrom.accrualStartBlock = currentBlock;
        }

        emit Transfer(from, address(0), amount);
    }
}
