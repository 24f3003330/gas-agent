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
    uint256 public immutable emissionRatePerBlock;

    mapping(address => mapping(address => uint256)) public allowance;

    mapping(address => uint256) internal _balance;
    mapping(address => uint256) internal _accrualStartBlock;
    uint256 internal _currAccrued;
    uint256 internal _currEmissionBlockNum;
    uint256 internal _currNumAccruers;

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

        uint256 fromBalance = balanceOf(from);
        _balance[from] = fromBalance - amount;

        unchecked {
            _balance[to] += amount;
        }

        if (_accrualStartBlock[from] != 0) {
            _accrualStartBlock[from] = block.number;
        }

        emit Transfer(from, to, amount);
    }

    function transfer(address to, uint256 amount) public virtual returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) public virtual returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount;
        }

        _transfer(from, to, amount);
        return true;
    }

    function balanceOf(address addr) public view virtual returns (uint256) {
        uint256 startBlock = _accrualStartBlock[addr];
        if (startBlock == 0) {
            return _balance[addr];
        }
        return _balance[addr] + (block.number - startBlock) * emissionRatePerBlock;
    }

    function totalSupply() public view virtual returns (uint256) {
        return _currAccrued + (block.number - _currEmissionBlockNum
