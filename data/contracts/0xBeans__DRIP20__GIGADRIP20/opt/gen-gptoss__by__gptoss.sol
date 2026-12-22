pragma solidity ^0.8.0;

abstract contract GIGADRIP20 {
    // Errors
    error UserNotAccruing();
    error ERC20_TransferToZeroAddress();

    // Events
    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    // ERC20 metadata
    string public immutable name;
    string public immutable symbol;
    uint8 public immutable decimals;

    // ERC20 allowances
    mapping(address => mapping(address => uint256)) public allowance;

    // Emission parameters
    uint256 public immutable emissionRatePerBlock;

    // Accrual data per address
    struct Accruer {
        uint256 balance;
        uint128 accrualStartBlock;
        uint128 multiplier;
    }

    // Internal storage
    mapping(address => Accruer) internal _accruers;

    uint256 private _currAccrued;
    uint128 private _currEmissionBlockNum;
    uint128 private _currEmissionMultiple;

    // Constructor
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

    // ERC20 standard functions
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

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public virtual returns (bool) {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            unchecked {
                allowance[from][msg.sender] = allowed - amount;
            }
        }

        _transfer(from, to, amount);
        return true;
    }

    // View functions
    function balanceOf(address addr) public view returns (uint256) {
        Accruer storage a = _accruers[addr];
        if (a.accrualStartBlock == 0) {
            return a.balance;
        }
        unchecked {
            uint256 blocksPassed = block.number - uint256(a.accrualStartBlock);
            uint256 accrued = blocksPassed * emissionRatePerBlock * uint256(a.multiplier);
            return a.balance + accrued;
        }
    }

    function totalSupply() public view returns (uint256) {
        unchecked {
            uint256 blocksPassed = block.number - uint256(_currEmissionBlockNum);
            uint256 accrued = blocksPassed * emissionRatePerBlock * uint256(_currEmissionMultiple);
            return _currAccrued + accrued;
        }
    }

    // Internal core logic
    function _transfer(
        address from,
        address to,
        uint256 amount
    ) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        uint256 fromBalance = balanceOf(from);
        uint256 newFromBalance = fromBalance - amount; // underflow reverts automatically

        Accruer storage aFrom = _accruers[from];
        aFrom.balance = newFromBalance;

        if (aFrom.accrualStartBlock != 0) {
            aFrom.accrualStartBlock = uint128(block.number);
        }

        Accruer storage aTo = _accruers[to];
        unchecked {
            aTo.balance += amount;
        }

        emit Transfer(from, to, amount);
    }

    function _startDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage a = _accruers[addr];

        if (a.accrualStartBlock != 0) {
            a.balance = balanceOf(addr);
        } else {
            emit Transfer(address(0), addr, 0);
        }

        _currAccrued = totalSupply();
        _currEmissionBlockNum = uint128(block.number);
        a.accrualStartBlock = uint128(block.number);

        unchecked {
            _currEmissionMultiple += multiplier;
            a.multiplier += multiplier;
        }
    }

    function _stopDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage a = _accruers[addr];
        if (a.accrualStartBlock == 0) revert UserNotAccruing();

        a.balance = balanceOf(addr);
        _currAccrued = totalSupply();
        _currEmissionBlockNum = uint128(block.number);

        unchecked {
            _currEmissionMultiple -= multiplier;
            a.multiplier -= multiplier;
        }

        if (a.multiplier == 0) {
            a.accrualStartBlock = 0;
        } else {
            a.accrualStartBlock = uint128(block.number);
        }
    }

    function _mint(address to, uint256 amount) internal virtual {
        unchecked {
            _currAccrued += amount;
            _accruers[to].balance += amount;
        }
        emit Transfer(address(0), to, amount);
    }

    function _burn(address from, uint256 amount) internal virtual {
        _currAccrued = totalSupply();
        _currEmissionBlockNum = uint128(block.number);

        Accruer storage a = _accruers[from];
        uint256 newBalance = balanceOf(from) - amount; // underflow reverts automatically
        a.balance = newBalance;

        unchecked {
            _currAccrued -= amount;
        }

        if (a.accrualStartBlock != 0) {
            a.accrualStartBlock = uint128(block.number);
        }

        emit Transfer(from, address(0), amount);
    }
}
