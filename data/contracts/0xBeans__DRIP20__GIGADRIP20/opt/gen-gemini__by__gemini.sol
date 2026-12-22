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

    uint256 internal _currAccrued;
    uint128 internal _currEmissionBlockNum;
    uint128 internal _currEmissionMultiple;

    mapping(address => Accruer) internal accruers;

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

    function transfer(address to, uint256 amount) public virtual returns (bool) {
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
            allowance[from][msg.sender] = allowed - amount;
        }

        _transfer(from, to, amount);
        return true;
    }

    function balanceOf(address addr) public view returns (uint256) {
        Accruer storage accruer = accruers[addr];
        uint128 startBlock = accruer.accrualStartBlock;
        if (startBlock == 0) {
            return accruer.balance;
        }
        unchecked {
            return (uint256(block.number) - startBlock) * emissionRatePerBlock * accruer.multiplier + accruer.balance;
        }
    }

    function totalSupply() public view returns (uint256) {
        unchecked {
            return _currAccrued + (uint256(block.number) - _currEmissionBlockNum) * emissionRatePerBlock * _currEmissionMultiple;
        }
    }

    function _transfer(
        address from,
        address to,
        uint256 amount
    ) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        Accruer storage fromAccruer = accruers[from];
        uint128 startBlock = fromAccruer.accrualStartBlock;
        uint256 fromBalance;
        if (startBlock == 0) {
            fromBalance = fromAccruer.balance;
        } else {
            unchecked {
                fromBalance = (uint256(block.number) - startBlock) * emissionRatePerBlock * fromAccruer.multiplier + fromAccruer.balance;
            }
            fromAccruer.accrualStartBlock = uint128(block.number);
        }
        fromAccruer.balance = fromBalance - amount;

        unchecked {
            accruers[to].balance += amount;
        }

        emit Transfer(from, to, amount);
    }

    function _startDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage accruer = accruers[addr];
        uint128 startBlock = accruer.accrualStartBlock;
        if (startBlock != 0) {
            unchecked {
                accruer.balance = (uint256(block.number) - startBlock) * emissionRatePerBlock * accruer.multiplier + accruer.balance;
            }
        } else {
            emit Transfer(address(0), addr, 0);
        }

        unchecked {
            _currAccrued += (uint256(block.number) - _currEmissionBlockNum) * emissionRatePerBlock * _currEmissionMultiple;
            _currEmissionBlockNum = uint128(block.number);
            accruer.accrualStartBlock = uint128(block.number);

            _currEmissionMultiple += multiplier;
            accruer.multiplier += multiplier;
        }
    }

    function _stopDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage accruer = accruers[addr];
        uint128 startBlock = accruer.accrualStartBlock;
        if (startBlock == 0) revert UserNotAccruing();

        unchecked {
            accruer.balance = (uint256(block.number) - startBlock) * emissionRatePerBlock * accruer.multiplier + accruer.balance;
            _currAccrued += (uint256(block.number) - _currEmissionBlockNum) * emissionRatePerBlock * _currEmissionMultiple;
            _currEmissionBlockNum = uint128(block.number);
        }

        _currEmissionMultiple -= multiplier;
        uint128 newMultiplier = accruer.multiplier - multiplier;
        accruer.multiplier = newMultiplier;

        if (newMultiplier == 0) {
            accruer.accrualStartBlock = 0;
        } else {
            accruer.accrualStartBlock = uint128(block.number);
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
        Accruer storage accruer = accruers[from];
        uint128 startBlock = accruer.accrualStartBlock;
        uint256 fromBalance;
        if (startBlock == 0) {
            fromBalance = accruer.balance;
        } else {
            unchecked {
                fromBalance = (uint256(block.number) - startBlock) * emissionRatePerBlock * accruer.multiplier + accruer.balance;
            }
            accruer.accrualStartBlock = uint128(block.number);
        }

        accruer.balance = fromBalance - amount;

        unchecked {
            _currAccrued = _currAccrued + (uint256(block.number) - _currEmissionBlockNum) * emissionRatePerBlock * _currEmissionMultiple - amount;
            _currEmissionBlockNum = uint128(block.number);
        }

        emit Transfer(from, address(0), amount);
    }
}
