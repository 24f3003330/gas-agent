// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.13;

import {ERC20} from "@solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "@solmate/utils/SafeTransferLib.sol";
import {ERC1155} from "./interfaces/ERC1155.sol";
import {IVikalpa} from "./interfaces/IVikalpa.sol";

/// @title Vikalpa
/// @notice Vanilla call and put options market using ERC1155 option and position tokens.
/// @dev REVIEW BEFORE DEPLOYMENT:
/// 1. The interface sources were not available when this was written. Struct field names are assumed:
///    Option {underlyingAsset, exerciseAsset, isCall, underlyingAmount, exerciseAmount, premium,
///    expiry, exerciseTs, randomSeed}. Info.optionType is assumed to be the `isCall` flag.
/// 2. WARNING: put liquidation follows the specification, but the specified formula is unsafe.
///    It can drain collateral or make liquidation revert when the two per-option amounts differ.
///    See the note in `liquidate`.
/// 3. Only options acquired through `buy` can be exercised, limited to the amount the caller bought.
///    This stops unsold or transferred tokens from consuming other users' collateral.
contract Vikalpa is ERC1155, IVikalpa {
    using SafeTransferLib for ERC20;

    enum TokenKind {
        None,
        Option,
        Position
    }

    mapping(uint256 => uint256[]) public unboughtPositionByOptions;
    mapping(address => uint256[]) public unexercisedPositionsByAccount;

    uint256 private _nextId = 1;
    uint256 private _lock = 1;

    mapping(uint256 => TokenKind) private _tokenKind;
    mapping(bytes32 => uint256) private _optionIdByHash;
    mapping(uint256 => Option) private _options;
    mapping(uint256 => Position) private _positions;
    /// @dev buyer => positionId => amount bought from that position and not yet exercised.
    mapping(address => mapping(uint256 => uint256)) private _exercisable;

    modifier nonReentrant() {
        require(_lock == 1, "REENTRANCY");
        _lock = 2;
        _;
        _lock = 1;
    }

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
        TokenKind kind = _tokenKind[_tokenId];
        if (kind == TokenKind.None) revert InvalidToken(_tokenId);

        bool isPosition = kind == TokenKind.Position;
        uint256 optionId = isPosition ? _positions[_tokenId].optionId : _tokenId;
        Option storage option = _options[optionId];

        info.optionType = option.isCall;
        info.underlyingAsset = option.underlyingAsset;
        info.exerciseAsset = option.exerciseAsset;

        // Expired tokens carry no amounts.
        if (option.expiry <= block.timestamp) return info;

        if (isPosition) {
            Position storage position = _positions[_tokenId];
            info.underlyingAmount =
                uint256(option.underlyingAmount) * (position.amountWritten - position.amountExercised);
            info.exerciseAmount = uint256(option.exerciseAmount) * position.amountExercised;
        } else {
            info.underlyingAmount = option.underlyingAmount;
            info.exerciseAmount = option.exerciseAmount;
        }
    }

    function newOption(Option memory _option) external returns (uint256) {
        if (_option.expiry < block.timestamp + 1 days) revert ExpiredOption();
        if (_option.underlyingAsset == _option.exerciseAsset) {
            revert InvalidAssets(_option.underlyingAsset, _option.exerciseAsset);
        }
        if (_option.expiry < _option.exerciseTs + 1 days) {
            revert ExerciseWindowTooShort(_option.exerciseTs, _option.expiry);
        }
        if (
            ERC20(_option.underlyingAsset).totalSupply() < _option.underlyingAmount
                || ERC20(_option.exerciseAsset).totalSupply() < _option.exerciseAmount
        ) revert InvalidAmount();

        // The seed is excluded from the option's identity.
        _option.randomSeed = 0;
        bytes32 optionHash = keccak256(abi.encode(_option));

        uint256 id = _optionIdByHash[optionHash];
        if (id != 0) return id;

        id = _nextId++;
        _option.randomSeed = uint160(uint256(optionHash));
        _tokenKind[id] = TokenKind.Option;
        _options[id] = _option;
        _optionIdByHash[optionHash] = id;

        _emitNewOption(id, _option);
        return id;
    }

    function write(uint256 _optionId, uint80 _amount) external nonReentrant returns (uint256 positionId) {
        Option storage option = _activeOption(_optionId);

        positionId = _nextId++;
        _tokenKind[positionId] = TokenKind.Position;

        Position storage position = _positions[positionId];
        position.optionId = _optionId;
        position.amountWritten = _amount;
        position.writer = msg.sender;

        unboughtPositionByOptions[_optionId].push(positionId);

        address collateral = option.isCall ? option.underlyingAsset : option.exerciseAsset;
        uint256 perOption = option.isCall ? option.underlyingAmount : option.exerciseAmount;
        ERC20(collateral).safeTransferFrom(msg.sender, address(this), perOption * _amount);

        _mint(msg.sender, _optionId, _amount, "");
        _mint(msg.sender, positionId, 1, "");

        emit OptionWritten(msg.sender, positionId, _optionId, _amount);
    }

    function buy(uint256 _optionId, uint80 _amount) external nonReentrant {
        Option storage option = _activeOption(_optionId);
        if (unboughtPositionByOptions[_optionId].length == 0) revert NoOption();

        uint80 allocated = _deal(_optionId, _amount, option.randomSeed);
        if (allocated == 0 && _amount != 0) revert NoOption();

        option.randomSeed =
            uint160(uint256(keccak256(abi.encode(option.randomSeed, msg.sender, allocated, block.timestamp))));

        ERC20(option.exerciseAsset).safeTransferFrom(
            msg.sender, address(this), uint256(option.premium) * allocated
        );

        emit OptionsBought(msg.sender, _optionId, allocated);
    }

    function exercise(uint256 _optionId, uint80 _amount) external nonReentrant {
        if (_tokenKind[_optionId] != TokenKind.Option) revert InvalidToken(_optionId);
        if (balanceOf[msg.sender][_optionId] < _amount) revert NotEnoughBalance(msg.sender, _optionId);

        Option storage option = _options[_optionId];

        if (option.expiry <= block.timestamp) {
            _burn(msg.sender, _optionId, _amount);
            return;
        }
        if (block.timestamp < option.exerciseTs) revert EarlyExercise(_optionId, option.exerciseTs);

        _assignExercise(_optionId, _amount);
        _burn(msg.sender, _optionId, _amount);

        uint256 optionAmount = uint256(option.underlyingAmount) * _amount;
        uint256 exerciseAmount = uint256(option.exerciseAmount) * _amount;
        ERC20 underlying = ERC20(option.underlyingAsset);
        ERC20 exerciseToken = ERC20(option.exerciseAsset);

        if (option.isCall) {
            exerciseToken.safeTransferFrom(msg.sender, address(this), exerciseAmount);
            underlying.safeTransfer(msg.sender, optionAmount);
        } else {
            underlying.safeTransferFrom(msg.sender, address(this), optionAmount);
            exerciseToken.safeTransfer(msg.sender, exerciseAmount);
        }

        emit OptionExercised(msg.sender, _optionId, _amount);
    }

    function liquidate(uint256 _positionId) external nonReentrant {
        if (_tokenKind[_positionId] != TokenKind.Position) revert InvalidToken(_positionId);

        Position storage position = _positions[_positionId];
        // Checked before the balance: liquidation burns the token, which would otherwise mask this error.
        if (position.liquidated) revert AlreadyLiquidated(_positionId);
        if (balanceOf[msg.sender][_positionId] != 1) revert NotEnoughBalance(msg.sender, _positionId);

        Option storage option = _options[position.optionId];
        if (option.expiry > block.timestamp) revert EarlyLiquidation(_positionId, option.expiry);

        uint256 exerciseAmount = uint256(position.amountExercised) * option.exerciseAmount;
        uint256 underlyingAmount =
            uint256(position.amountWritten - position.amountExercised) * option.underlyingAmount;
        uint256 premiumAmount = uint256(option.premium) * position.amountBought;

        position.liquidated = true;
        _burn(msg.sender, _positionId, 1);

        ERC20 underlying = ERC20(option.underlyingAsset);
        ERC20 exerciseToken = ERC20(option.exerciseAsset);

        if (premiumAmount != 0) exerciseToken.safeTransfer(msg.sender, premiumAmount);

        if (option.isCall) {
            underlying.safeTransfer(msg.sender, underlyingAmount);
            exerciseToken.safeTransfer(msg.sender, exerciseAmount);
        } else {
            // WARNING: implemented as specified. Economically correct settlement would send
            // amountExercised * option.underlyingAmount of the underlying asset, and
            // (amountWritten - amountExercised) * option.exerciseAmount of the exercise asset.
            underlying.safeTransfer(msg.sender, exerciseAmount);
            exerciseToken.safeTransfer(msg.sender, underlyingAmount);
        }

        emit OptionLiquidated(msg.sender, _positionId);
    }

    function _activeOption(uint256 _optionId) private view returns (Option storage option) {
        if (_tokenKind[_optionId] != TokenKind.Option) revert InvalidToken(_optionId);
        option = _options[_optionId];
        if (option.expiry <= block.timestamp) revert ExpiredOption();
    }

    /// @dev Fills a purchase from unbought positions, starting at a pseudo-random index.
    /// Writers who no longer hold enough option tokens are only filled up to their balance.
    function _deal(uint256 _optionId, uint80 _amount, uint256 _seed) private returns (uint80 allocated) {
        uint256[] storage unbought = unboughtPositionByOptions[_optionId];
        uint256 index = _seed % unbought.length;
        uint256 skipped;
        uint80 remaining = _amount;

        while (remaining != 0 && skipped < unbought.length) {
            index %= unbought.length;
            uint256 positionId = unbought[index];
            Position storage position = _positions[positionId];
            uint256 available = position.amountWritten - position.amountBought;

            uint256 take = available < remaining ? available : remaining;
            uint256 writerBalance = balanceOf[position.writer][_optionId];
            if (writerBalance < take) take = writerBalance;

            if (take != 0) {
                _fill(positionId, _optionId, uint80(take));
                remaining -= uint80(take);
            }

            if (take == available) {
                unbought[index] = unbought[unbought.length - 1];
                unbought.pop();
            } else {
                ++index;
                ++skipped;
            }
        }

        return _amount - remaining;
    }

    /// @dev Records a purchase from one position and moves the option tokens to the buyer.
    function _fill(uint256 _positionId, uint256 _optionId, uint80 _amount) private {
        Position storage position = _positions[_positionId];
        address writer = position.writer;

        position.amountBought += _amount;

        if (_exercisable[msg.sender][_positionId] == 0) {
            unexercisedPositionsByAccount[msg.sender].push(_positionId);
        }
        _exercisable[msg.sender][_positionId] += _amount;

        // Moved directly because the buyer is not an approved operator of the writer.
        balanceOf[writer][_optionId] -= _amount;
        balanceOf[msg.sender][_optionId] += _amount;
        emit TransferSingle(msg.sender, writer, msg.sender, _optionId, _amount);

        emit OptionBoughtFromWriter(msg.sender, writer, _positionId, _optionId, _amount);
    }

    /// @dev Assigns an exercise to the positions the caller bought from.
    function _assignExercise(uint256 _optionId, uint80 _amount) private {
        uint256[] storage held = unexercisedPositionsByAccount[msg.sender];
        uint80 remaining = _amount;
        uint256 i;

        while (remaining != 0 && i < held.length) {
            uint256 positionId = held[i];
            Position storage position = _positions[positionId];
            if (position.optionId != _optionId) {
                ++i;
                continue;
            }

            uint256 available = _exercisable[msg.sender][positionId];
            uint80 take = available < remaining ? uint80(available) : remaining;

            position.amountExercised += take;
            _exercisable[msg.sender][positionId] = available - take;
            remaining -= take;

            if (available == take) {
                held[i] = held[held.length - 1];
                held.pop();
            } else {
                ++i;
            }
        }

        if (remaining != 0) revert NotEnoughBalance(msg.sender, _optionId);
    }

    /// @dev Kept separate to avoid "stack too deep".
    function _emitNewOption(uint256 _id, Option memory _option) private {
        emit NewOptionCreated(
            _id,
            _option.underlyingAsset,
            _option.exerciseAsset,
            _option.isCall,
            _option.underlyingAmount,
            _option.exerciseAmount,
            _option.expiry,
            _option.exerciseTs
        );
    }
}
