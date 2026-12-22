pragma solidity ^0.8.0;

abstract contract GIGADRIP20 {
    error UserNotAccruing();
    error ERC20_TransferToZeroAddress();
    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval( address indexed owner, address indexed spender, uint256 amount );

    string public name;
    string public symbol;
    uint8 public immutable decimals;
    mapping(address => mapping(address => uint256)) public allowance;

    struct Accruer { uint256 balance; uint128 accrualStartBlock; uint128 multiplier; }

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
        Accruer storage a = accruers[addr];
        if (a.accrualStartBlock == 0) {
            return a.balance;
        }
        return
            (block.number - a.accrualStartBlock) *
            emissionRatePerBlock *
            a.multiplier +
            a.balance;
    }

    function totalSupply() public view returns (uint256) {
        return
            _currAccrued +
            (block.number - _currEmissionBlockNum) *
            emissionRatePerBlock *
            _currEmissionMultiple;
    }

    function _transfer(address from, address to, uint256 amount) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        Accruer storage fromAccruer = accruers[from];
        fromAccruer.balance = balanceOf(from) - amount;
        if (fromAccruer.accrualStartBlock != 0) {
            fromAccruer.accrualStartBlock = uint128(block.number);
        }

        unchecked {
            accruers[to].balance += amount;
        }

        emit Transfer(from, to, amount);
    }

    function _startDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage a = accruers[addr];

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
        Accruer storage a = accruers[addr];
        if (a.accrualStartBlock == 0) revert UserNotAccruing();

        a.balance = balanceOf(addr);
        _currAccrued = totalSupply();
        _currEmissionBlockNum = uint128(block.number);

        _currEmissionMultiple -= multiplier;
        a.multiplier -= multiplier;

        a.accrualStartBlock = a.multiplier == 0 ? 0 : uint128(block.number);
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
        _currEmissionBlockNum = uint128(block.number);

        Accruer storage a = accruers[from];
        a.balance = balanceOf(from) - amount;

        unchecked {
            _currAccrued -= amount;
        }

        if (a.accrualStartBlock != 0) {
            a.accrualStartBlock = uint128(block.number);
        }

        emit Transfer(from, address(0), amount);
    }
}
