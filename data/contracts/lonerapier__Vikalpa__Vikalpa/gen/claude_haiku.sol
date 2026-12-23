pragma solidity >=0.8.13;

import {ERC20} from "@solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "@solmate/utils/SafeTransferLib.sol";
import {ERC1155} from "./interfaces/ERC1155.sol";
import {IVikalpa} from "./interfaces/IVikalpa.sol";

contract Vikalpa is ERC1155, IVikalpa {
    using SafeTransferLib for ERC20;

    uint256 private _nextId = 1;

    mapping(uint256 => bool) private _isOption;
    mapping(uint256 => bool) private _isPosition;
    mapping(bytes32 => uint256) private _optionIdByHash;
    mapping(uint256 => Option) private _options;
    mapping(uint256 => Position) private _positions;

    mapping(uint256 => uint256[]) public unboughtPositionByOptions;
    mapping(address => uint256[]) public unexercisedPositionsByAccount;

    // Amount of each position's option units currently held by an account.
    mapping(address => mapping(uint256 => uint256)) private _holdings;

    function uri(uint256) public pure override returns (string memory) {
        return "";
    }

    function getOption(uint256 _optionId) public view returns (Option memory) {
        return _options[_optionId];
    }

    function getPosition(uint256 _positionId) public view returns (Position memory) {
        return _positions[_positionId];
    }

    function getTokenInfo(uint256 _tokenId) external view returns (Info memory info) {
        if (_isOption[_tokenId]) {
            Option memory o = _options[_tokenId];
            bool expired = o.expiry <= block.timestamp;
            info = Info({
                optionType: o.isCall,
                underlyingAsset: o.underlying,
                exerciseAsset: o.exercise,
                underlyingAmount: expired ? 0 : o.underlyingAmount,
                exerciseAmount: expired ? 0 : o.exerciseAmount
            });
        } else if (_isPosition[_tokenId]) {
            Position memory p = _positions[_tokenId];
            Option memory o = _options[p.optionId];
            bool expired = o.expiry <= block.timestamp;
            info = Info({
                optionType: o.isCall,
                underlyingAsset: o.underlying,
                exerciseAsset: o.exercise,
                underlyingAmount: expired
                    ? 0
                    : o.underlyingAmount * (uint256(p.amountWritten) - p.amountExercised),
                exerciseAmount: expired ? 0 : o.exerciseAmount * uint256(p.amountExercised)
            });
        } else {
            revert InvalidToken(_tokenId);
        }
    }

    function newOption(Option memory _option) external returns (uint256) {
        if (_option.expiry < block.timestamp + 1 days) revert ExpiredOption();
        if (_option.underlying == _option.exercise) {
            revert InvalidAssets(_option.underlying, _option.exercise);
        }
        if (_option.expiry < _option.exerciseTs + 1 days) {
            revert ExerciseWindowTooShort(_option.exerciseTs, _option.expiry);
        }
        if (
            ERC20(_option.underlying).totalSupply() < _option.underlyingAmount
                || ERC20(_option.exercise).totalSupply() < _option.exerciseAmount
        ) {
            revert InvalidAmount();
        }

        bytes32 hash = keccak256(
            abi.encode(
                _option.underlying,
                _option.exercise,
                _option.isCall,
                _option.underlyingAmount,
                _option.exerciseAmount,
                _option.premium,
                _option.expiry,
                _option.exerciseTs
            )
        );

        uint256 existing = _optionIdByHash[hash];
        if (existing != 0) return existing;

        uint256 id = _nextId++;
        uint256 seed = uint256(hash);

        _options[id] = Option({
            underlying: _option.underlying,
            exercise: _option.exercise,
            isCall: _option.isCall,
            underlyingAmount: _option.underlyingAmount,
            exerciseAmount: _option.exerciseAmount,
            premium: _option.premium,
            expiry: _option.expiry,
            exerciseTs: _option.exerciseTs,
            randomSeed: seed
        });
        _isOption[id] = true;
        _optionIdByHash[hash] = id;

        emit NewOptionCreated(
            id,
            _option.underlying,
            _option.exercise,
            _option.isCall,
            _option.underlyingAmount,
            _option.exerciseAmount,
            _option.expiry,
            _option.exerciseTs
        );

        return id;
    }

    function write(uint256 _optionId, uint80 _amount) external returns (uint256 positionId) {
        if (!_isOption[_optionId]) revert InvalidToken(_optionId);
        Option storage opt = _options[_optionId];
        if (opt.expiry <= block.timestamp) revert ExpiredOption();

        if (opt.isCall) {
            ERC20(opt.underlying).safeTransferFrom(
                msg.sender, address(this), opt.underlyingAmount * _amount
            );
        } else {
            ERC20(opt.exercise).safeTransferFrom(
                msg.sender, address(this), opt.exerciseAmount * _amount
            );
        }

        positionId = _nextId++;
        _isPosition[positionId] = true;
        _positions[positionId] = Position({
            optionId: _optionId,
            amountWritten: _amount,
            amountBought: 0,
            amountExercised: 0,
            writer: msg.sender,
            liquidated: false
        });
        unboughtPositionByOptions[_optionId].push(positionId);

        _mint(msg.sender, _optionId, _amount, "");
        _mint(msg.sender, positionId, 1, "");

        emit OptionWritten(msg.sender, positionId, _optionId, _amount);
    }

    function buy(uint256 _optionId, uint80 _amount) external {
        if (!_isOption[_optionId]) revert InvalidToken(_optionId);
        Option storage opt = _options[_optionId];
        if (opt.expiry <= block.timestamp) revert ExpiredOption();
        if (unboughtPositionByOptions[_optionId].length == 0) revert NoOption();

        uint256 allocated = deal(_optionId, _amount);

        ERC20(opt.exercise).safeTransferFrom(msg.sender, address(this), allocated * opt.premium);

        emit OptionsBought(msg.sender, _optionId, _amount);
    }

    function exercise(uint256 _optionId, uint80 _amount) external {
        if (!_isOption[_optionId]) revert InvalidToken(_optionId);
        if (balanceOf(msg.sender, _optionId) < _amount) {
            revert NotEnoughBalance(msg.sender, _optionId);
        }

        Option storage opt = _options[_optionId];

        if (opt.expiry <= block.timestamp) {
            _burn(msg.sender, _optionId, _amount);
            return;
        }

        if (block.timestamp < opt.exerciseTs) revert EarlyExercise(_optionId, opt.exerciseTs);

        _consumeHoldings(msg.sender, _optionId, _amount);

        uint256 optionAmount = opt.underlyingAmount * _amount;
        uint256 exerciseAmount = opt.exerciseAmount * _amount;

        if (opt.isCall) {
            ERC20(opt.exercise).safeTransferFrom(msg.sender, address(this), exerciseAmount);
            ERC20(opt.underlying).safeTransfer(msg.sender, optionAmount);
        } else {
            ERC20(opt.underlying).safeTransferFrom(msg.sender, address(this), optionAmount);
            ERC20(opt.exercise).safeTransfer(msg.sender, exerciseAmount);
        }

        _burn(msg.sender, _optionId, _amount);

        emit OptionExercised(msg.sender, _optionId, _amount);
    }

    function liquidate(uint256 _positionId) external {
        if (!_isPosition[_positionId]) revert InvalidToken(_positionId);
        if (balanceOf(msg.sender, _positionId) != 1) {
            revert NotEnoughBalance(msg.sender, _positionId);
        }

        Position storage p = _positions[_positionId];
        if (p.liquidated) revert AlreadyLiquidated(_positionId);

        Option storage opt = _options[p.optionId];
        if (opt.expiry > block.timestamp) revert EarlyLiquidation(_positionId, opt.expiry);

        uint256 exerciseAmount = uint256(p.amountExercised) * opt.exerciseAmount;
        uint256 underlyingAmount =
            (uint256(p.amountWritten) - p.amountExercised) * opt.underlyingAmount;
        uint256 premiumAmount = uint256(p.amountBought) * opt.premium;

        p.liquidated = true;
        _burn(msg.sender, _positionId, 1);

        if (p.amountBought > 0) {
            ERC20(opt.exercise).safeTransfer(msg.sender, premiumAmount);
        }

        if (opt.isCall) {
            ERC20(opt.underlying).safeTransfer(msg.sender, underlyingAmount);
            ERC20(opt.exercise).safeTransfer(msg.sender, exerciseAmount);
        } else {
            ERC20(opt.underlying).safeTransfer(msg.sender, exerciseAmount);
            ERC20(opt.exercise).safeTransfer(msg.sender, underlyingAmount);
        }

        emit OptionLiquidated(msg.sender, _positionId);
    }

    /// @dev Allocates `_amount` option units across unbought positions of an option,
    /// starting at a seed-derived index. Moves option units from writers to the buyer
    /// and records the buyer's holdings. Returns the allocated amount.
    function deal(uint256 _optionId, uint80 _amount) internal returns (uint256 allocated) {
        Option storage opt = _options[_optionId];
        uint256[] storage list = unboughtPositionByOptions[_optionId];

        uint256 cursor = list.length == 0 ? 0 : opt.randomSeed % list.length;
        uint256 remaining = _amount;

        while (remaining > 0 && list.length > 0) {
            if (cursor >= list.length) cursor = 0;

            uint256 posId = list[cursor];
            Position storage p = _positions[posId];

            uint256 take = uint256(p.amountWritten) - p.amountBought;
            if (take > remaining) take = remaining;

            address writer = p.writer;
            p.amountBought += uint80(take);
            remaining -= take;
            allocated += take;

            _burn(writer, _optionId, take);
            _mint(msg.sender, _optionId, take, "");

            uint256 prev = _holdings[msg.sender][posId];
            if (prev == 0) unexercisedPositionsByAccount[msg.sender].push(posId);
            _holdings[msg.sender][posId] = prev + take;

            emit OptionBoughtFromWriter(msg.sender, writer, posId, _optionId, uint80(take));

            if (p.amountBought == p.amountWritten) {
                list[cursor] = list[list.length - 1];
                list.pop();
            } else {
                cursor++;
            }
        }

        opt.randomSeed = uint256(keccak256(abi.encodePacked(opt.randomSeed, msg.sender, _amount)));
    }

    /// @dev Reduces the account's holdings for the option's positions by `_amount`,
    /// increasing each position's `amountExercised`. Reverts if holdings are insufficient.
    function _consumeHoldings(address _account, uint256 _optionId, uint256 _amount) private {
        uint256[] storage list = unexercisedPositionsByAccount[_account];
        uint256 remaining = _amount;
        uint256 i;

        while (i < list.length && remaining > 0) {
            uint256 posId = list[i];

            if (_positions[posId].optionId != _optionId) {
                i++;
                continue;
            }

            uint256 held = _holdings[_account][posId];
            uint256 take = held < remaining ? held : remaining;

            _positions[posId].amountExercised += uint80(take);
            remaining -= take;
            _holdings[_account][posId] = held - take;

            if (held == take) {
                list[i] = list[list.length - 1];
                list.pop();
            } else {
                i++;
            }
        }

        if (remaining > 0) revert NotEnoughBalance(_account, _optionId);
    }
}
