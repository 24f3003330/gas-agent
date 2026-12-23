pragma solidity >=0.8.13;

import {ERC20} from "@solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "@solmate/utils/SafeTransferLib.sol";
import {ERC1155} from "./interfaces/ERC1155.sol";
import {IVikalpa} from "./interfaces/IVikalpa.sol";

contract Vikalpa is ERC1155, IVikalpa {
    using SafeTransferLib for ERC20;

    enum TokenType { None, Option, Position }

    mapping(uint256 => uint256[]) public unboughtPositionByOptions;
    mapping(address => uint256[]) public unexercisedPositionsByAccount;

    uint256 private _nextTokenId = 1;
    mapping(uint256 => TokenType) private _tokenType;
    mapping(bytes32 => uint256) private _optionHashes;
    mapping(uint256 => Option) private _options;
    mapping(uint256 => Position) private _positions;

    function uri(uint256) public pure override returns (string memory) {
        return "";
    }

    function getOption(uint256 _optionId) public view returns (Option memory) {
        if (_tokenType[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        return _options[_optionId];
    }

    function getPosition(uint256 _positionId) public view returns (Position memory) {
        if (_tokenType[_positionId] != TokenType.Position) revert InvalidToken(_positionId);
        return _positions[_positionId];
    }

    function getTokenInfo(uint256 _tokenId) external view returns (Info memory info) {
        TokenType tType = _tokenType[_tokenId];
        if (tType == TokenType.Option) {
            Option memory opt = _options[_tokenId];
            info.optionType = opt.isCall;
            info.underlyingAsset = opt.underlying;
            info.exerciseAsset = opt.exercise;
            if (block.timestamp >= opt.expiry) {
                info.underlyingAmount = 0;
                info.exerciseAmount = 0;
            } else {
                info.underlyingAmount = opt.underlyingAmt;
                info.exerciseAmount = opt.exerciseAmt;
            }
        } else if (tType == TokenType.Position) {
            Position memory pos = _positions[_tokenId];
            Option memory opt = _options[pos.optionId];
            info.optionType = opt.isCall;
            info.underlyingAsset = opt.underlying;
            info.exerciseAsset = opt.exercise;
            if (block.timestamp >= opt.expiry) {
                info.underlyingAmount = 0;
                info.exerciseAmount = 0;
            } else {
                info.underlyingAmount = opt.underlyingAmt * (pos.amountWritten - pos.amountExercised);
                info.exerciseAmount = opt.exerciseAmt * pos.amountExercised;
            }
        } else {
            revert InvalidToken(_tokenId);
        }
    }

    function newOption(Option memory _option) external returns (uint256) {
        if (_option.expiry < block.timestamp + 1 days) revert ExpiredOption();
        if (_option.underlying == _option.exercise) revert InvalidAssets(_option.underlying, _option.exercise);
        if (_option.expiry < _option.exerciseTs + 1 days) revert ExerciseWindowTooShort(_option.exerciseTs, _option.expiry);
        if (ERC20(_option.underlying).totalSupply() < _option.underlyingAmt || ERC20(_option.exercise).totalSupply() < _option.exerciseAmt) {
            revert InvalidAmount();
        }

        bytes32 optHash = keccak256(
            abi.encodePacked(
                _option.underlying,
                _option.exercise,
                _option.isCall,
                _option.underlyingAmt,
                _option.exerciseAmt,
                _option.premium,
                _option.expiry,
                _option.exerciseTs
            )
        );

        uint256 existingId = _optionHashes[optHash];
        if (existingId != 0) {
            return existingId;
        }

        uint256 newId = _nextTokenId++;
        uint256 seed = uint256(optHash);

        _option = Option({
            underlying: _option.underlying,
            exercise: _option.exercise,
            isCall: _option.isCall,
            underlyingAmt: _option.underlyingAmt,
            exerciseAmt: _option.exerciseAmt,
            premium: _option.premium,
            expiry: _option.expiry,
            exerciseTs: _option.exerciseTs,
            randomSeed: seed
        });

        _tokenType[newId] = TokenType.Option;
        _options[newId] = _option;
        _optionHashes[optHash] = newId;

        emit NewOptionCreated(
            newId,
            _option.underlying,
            _option.exercise,
            _option.isCall,
            _option.underlyingAmt,
            _option.exerciseAmt,
            _option.expiry,
            _option.exerciseTs
        );

        return newId;
    }

    function write(uint256 _optionId, uint80 _amount) external returns (uint256 positionId) {
        if (_tokenType[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        Option memory opt = _options[_optionId];
        if (block.timestamp >= opt.expiry) revert ExpiredOption();

        uint256 collateralAmt = opt.isCall ? (uint256(opt.underlyingAmt) * _amount) : (uint256(opt.exerciseAmt) * _amount);
        address collateralToken = opt.isCall ? opt.underlying : opt.exercise;

        ERC20(collateralToken).safeTransferFrom(msg.sender, address(this), collateralAmt);

        positionId = _nextTokenId++;
        _tokenType[positionId] = TokenType.Position;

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
        if (_tokenType[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        Option storage opt = _options[_optionId];
        if (block.timestamp >= opt.expiry) revert ExpiredOption();

        uint256[] storage unboughtList = unboughtPositionByOptions[_optionId];
        if (unboughtList.length == 0) revert NoOption();

        uint80 remainingToBuy = _amount;
        uint256 totalPremium = 0;

        uint256 seed = opt.randomSeed;

        struct Allocation {
            uint256 posId;
            address writer;
            uint80 fillAmt;
        }

        Allocation[] memory allocations = new Allocation[](unboughtList.length);
        uint256 allocCount = 0;

        uint256 idx = 0;
        while (remainingToBuy > 0 && unboughtList.length > 0) {
            seed = uint256(keccak256(abi.encodePacked(seed, block.timestamp, remainingToBuy, idx)));
            uint256 randomIndex = seed % unboughtList.length;
            uint256 posId = unboughtList[randomIndex];
            Position storage pos = _positions[posId];

            uint80 availableInPos = pos.amountWritten - pos.amountBought;
            uint80 fillAmt = remainingToBuy >= availableInPos ? availableInPos : remainingToBuy;

            pos.amountBought += fillAmt;
            remainingToBuy -= fillAmt;
            totalPremium += uint256(fillAmt) * opt.premium;

            allocations[allocCount++] = Allocation({
                posId: posId,
                writer: pos.writer,
                fillAmt: fillAmt
            });

            if (pos.amountBought == pos.amountWritten) {
                unboughtList[randomIndex] = unboughtList[unboughtList.length - 1];
                unboughtList.pop();
            }
            idx++;
        }

        if (remainingToBuy > 0) revert NoOption();

        opt.randomSeed = seed;

        ERC20(opt.exercise).safeTransferFrom(msg.sender, address(this), totalPremium);

        for (uint256 i = 0; i < allocCount; i++) {
            Allocation memory alloc = allocations[i];
            _safeTransferFrom(alloc.writer, msg.sender, _optionId, alloc.fillAmt, "");
            unexercisedPositionsByAccount[msg.sender].push(alloc.posId);
            emit OptionBoughtFromWriter(msg.sender, alloc.writer, alloc.posId, _optionId, alloc.fillAmt);
        }

        emit OptionsBought(msg.sender, _optionId, _amount);
    }

    function exercise(uint256 _optionId, uint80 _amount) external {
        if (_tokenType[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        if (balanceOf[msg.sender][_optionId] < _amount) revert NotEnoughBalance(msg.sender, _optionId);

        Option memory opt = _options[_optionId];

        if (block.timestamp >= opt.expiry) {
            _burn(msg.sender, _optionId, _amount);
            emit OptionExercised(msg.sender, _optionId, _amount);
            return;
        }

        if (block.timestamp < opt.exerciseTs) revert EarlyExercise(_optionId, opt.exerciseTs);

        uint256 optionAmt = uint256(opt.underlyingAmt) * _amount;
        uint256 exerciseAmt = uint256(opt.exerciseAmt) * _amount;

        uint256[] storage userPositions = unexercisedPositionsByAccount[msg.sender];
        uint80 remainingToExercise = _amount;

        for (uint256 i = 0; i < userPositions.length && remainingToExercise > 0; i++) {
            uint256 posId = userPositions[i];
            Position storage pos = _positions[posId];
            if (pos.optionId == _optionId) {
                uint80 exercisableInPos = pos.amountBought - pos.amountExercised;
                if (exercisableInPos > 0) {
                    uint80 take = remainingToExercise >= exercisableInPos ? exercisableInPos : remainingToExercise;
                    pos.amountExercised += take;
                    remainingToExercise -= take;
                }
            }
        }

        if (remainingToExercise > 0) revert NotEnoughBalance(msg.sender, _optionId);

        if (opt.isCall) {
            ERC20(opt.exercise).safeTransferFrom(msg.sender, address(this), exerciseAmt);
            ERC20(opt.underlying).safeTransfer(msg.sender, optionAmt);
        } else {
            ERC20(opt.underlying).safeTransferFrom(msg.sender, address(this), optionAmt);
            ERC20(opt.exercise).safeTransfer(msg.sender, exerciseAmt);
        }

        _burn(msg.sender, _optionId, _amount);
        emit OptionExercised(msg.sender, _optionId, _amount);
    }

    function liquidate(uint256 _positionId) external {
        if (_tokenType[_positionId] != TokenType.Position) revert InvalidToken(_positionId);
        if (balanceOf[msg.sender][_positionId] != 1) revert NotEnoughBalance(msg.sender, _positionId);
        Position storage pos = _positions[_positionId];
        if (pos.liquidated) revert AlreadyLiquidated(_positionId);

        Option memory opt = _options[pos.optionId];
        if (block.timestamp < opt.expiry) revert EarlyLiquidation(_positionId, opt.expiry);

        uint256 exerciseAmount = uint256(pos.amountExercised) * opt.exerciseAmt;
        uint256 underlyingAmount = uint256(pos.amountWritten - pos.amountExercised) * opt.underlyingAmt;

        if (pos.amountBought > 0) {
            uint256 premiumPayout = uint256(pos.amountBought) * opt.premium;
            ERC20(opt.exercise).safeTransfer(msg.sender, premiumPayout);
        }

        if (opt.isCall) {
            if (underlyingAmount > 0) {
                ERC20(opt.underlying).safeTransfer(msg.sender, underlyingAmount);
            }
            if (exerciseAmount > 0) {
                ERC20(opt.exercise).safeTransfer(msg.sender, exerciseAmount);
            }
        } else {
            if (exerciseAmount > 0) {
                ERC20(opt.underlying).safeTransfer(msg.sender, exerciseAmount);
            }
            if (underlyingAmount > 0) {
                ERC20(opt.exercise).safeTransfer(msg.sender, underlyingAmount);
            }
        }

        pos.liquidated = true;
        _burn(msg.sender, _positionId, 1);

        emit OptionLiquidated(msg.sender, _positionId);
    }
}
