pragma solidity ^0.8.0;

/// @title GIGADRIP20
/// @notice ERC20 base contract whose balances grow every block for addresses that are "dripping".
/// @dev Emissions are computed lazily: balances and total supply are settled only when the
/// parameters affecting them change.
abstract contract GIGADRIP20 {
    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    error UserNotAccruing();
    error ERC20_TransferToZeroAddress();

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(
        address indexed owner,
        address indexed spender,
        uint256 amount
    );

    /*//////////////////////////////////////////////////////////////
                             ERC20 STORAGE
    //////////////////////////////////////////////////////////////*/

    string public name;
    string public symbol;
    uint8 public immutable decimals;

    mapping(address => mapping(address => uint256)) public allowance;

    /*//////////////////////////////////////////////////////////////
                              DRIP STORAGE
    //////////////////////////////////////////////////////////////*/

    struct Accruer {
        uint256 balance;
        uint128 accrualStartBlock;
        uint128 multiplier;
    }

    uint256 public immutable emissionRatePerBlock;

    mapping(address => Accruer) private _accruers;

    /// @dev Supply settled as of `_currEmissionBlockNum`.
    uint256 private _currAccrued;
    /// @dev Block at which the global supply was last settled.
    uint128 private _currEmissionBlockNum;
    /// @dev Sum of all active multipliers.
    uint128 private _currEmissionMultiple;

    /*//////////////////////////////////////////////////////////////
                              CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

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

    /*//////////////////////////////////////////////////////////////
                              ERC20 LOGIC
    //////////////////////////////////////////////////////////////*/

    function approve(address spender, uint256 amount)
        public
        virtual
        returns (bool)
    {
        allowance[msg.sender][spender] = amount;

        emit Approval(msg.sender, spender, amount);

        return true;
    }

    function transfer(address to, uint256 amount)
        public
        virtual
        returns (bool)
    {
        _transfer(msg.sender, to, amount);

        return true;
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public virtual returns (bool) {
        uint256 allowed = allowance[from][msg.sender];

        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount;
        }

        _transfer(from, to, amount);

        return true;
    }

    function balanceOf(address addr) public view returns (uint256) {
        Accruer storage accruer = _accruers[addr];
        uint256 startBlock = accruer.accrualStartBlock;

        if (startBlock == 0) {
            return accruer.balance;
        }

        return
            (block.number - startBlock) *
            emissionRatePerBlock *
            accruer.multiplier +
            accruer.balance;
    }

    function totalSupply() public view returns (uint256) {
        return
            _currAccrued +
            (block.number - _currEmissionBlockNum) *
            emissionRatePerBlock *
            _currEmissionMultiple;
    }

    function _transfer(
        address from,
        address to,
        uint256 amount
    ) internal virtual {
        if (to == address(0)) revert ERC20_TransferToZeroAddress();

        Accruer storage fromAccruer = _accruers[from];

        fromAccruer.balance = balanceOf(from) - amount;

        if (fromAccruer.accrualStartBlock != 0) {
            fromAccruer.accrualStartBlock = uint128(block.number);
        }

        unchecked {
            _accruers[to].balance += amount;
        }

        emit Transfer(from, to, amount);
    }

    /*//////////////////////////////////////////////////////////////
                              DRIP LOGIC
    //////////////////////////////////////////////////////////////*/

    function _startDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage accruer = _accruers[addr];

        if (accruer.accrualStartBlock != 0) {
            accruer.balance = balanceOf(addr);
        } else {
            emit Transfer(address(0), addr, 0);
        }

        _settleSupply();

        accruer.accrualStartBlock = uint128(block.number);

        unchecked {
            _currEmissionMultiple += multiplier;
            accruer.multiplier += multiplier;
        }
    }

    function _stopDripping(address addr, uint128 multiplier) internal virtual {
        Accruer storage accruer = _accruers[addr];

        if (accruer.accrualStartBlock == 0) revert UserNotAccruing();

        accruer.balance = balanceOf(addr);
        _settleSupply();

        _currEmissionMultiple -= multiplier;

        uint128 newMultiplier = accruer.multiplier - multiplier;
        accruer.multiplier = newMultiplier;
        accruer.accrualStartBlock = newMultiplier == 0
            ? 0
            : uint128(block.number);
    }

    /*//////////////////////////////////////////////////////////////
                            MINT/BURN LOGIC
    //////////////////////////////////////////////////////////////*/

    function _mint(address to, uint256 amount) internal virtual {
        unchecked {
            _currAccrued += amount;
            _accruers[to].balance += amount;
        }

        emit Transfer(address(0), to, amount);
    }

    function _burn(address from, uint256 amount) internal virtual {
        _settleSupply();

        Accruer storage accruer = _accruers[from];

        accruer.balance = balanceOf(from) - amount;

        unchecked {
            _currAccrued -= amount;
        }

        if (accruer.accrualStartBlock != 0) {
            accruer.accrualStartBlock = uint128(block.number);
        }

        emit Transfer(from, address(0), amount);
    }

    /// @dev Folds pending emissions into `_currAccrued` and restarts the global accrual period.
    function _settleSupply() private {
        _currAccrued = totalSupply();
        _currEmissionBlockNum = uint128(block.number);
    }
}
