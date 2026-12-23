pragma solidity >=0.8.13;

import {ERC20} from "@solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "@solmate/utils/SafeTransferLib.sol";
import {ERC1155} from "./interfaces/ERC1155.sol";
import {IVikalpa} from "./interfaces/IVikalpa.sol";

contract Vikalpa is ERC1155, IVikalpa {
    using SafeTransferLib for ERC20;

    mapping(uint256 => uint256[]) public unboughtPositionByOptions;
    mapping(address => uint256[]) public unexercisedPositionsByAccount;

    enum TokenType {
        None,
        Option,
        Position
    }

    uint256 private nextTokenId = 1;
    mapping(uint256 => TokenType) private tokenTypes;
    mapping(bytes32 => uint256) private optionIds;
    mapping(uint256 => Option) private options;
    mapping(uint256 => Position) private positions;

    event NewOptionCreated(
        uint256 id,
        address underlying,
        address exercise,
        bool isCall,
        uint256 underlyingAmt,
        uint256 exerciseAmt,
        uint256 expiry,
        uint256 exerciseTs
    );
    event OptionWritten(address writer, uint256 positionId, uint256 optionId, uint80 amount);
    event OptionsBought(address buyer, uint256 optionId, uint80 amount);
    event OptionBoughtFromWriter(
        address buyer,
        address writer,
        uint256 positionId,
        uint256 optionId,
        uint80 amount
    );
    event OptionExercised(address user, uint256 optionId, uint80 amount);
    event OptionLiquidated(address user, uint256 positionId);

    error ExpiredOption();
    error InvalidAssets(address underlying, address exercise);
    error ExerciseWindowTooShort(uint256 exerciseTs, uint256 expiryTs);
    error InvalidAmount();
    error InvalidToken(uint256 id);
    error NoOption();
    error NotEnoughBalance(address account, uint256 id);
    error EarlyExercise(uint256 id, uint256 exerciseTs);
    error AlreadyLiquidated(uint256 id);
    error EarlyLiquidation(uint256 id, uint256 expiryTs);

    function uri(uint256) public pure override returns (string memory) {
        return "";
    }

    function getOption(uint256 _optionId) public view returns (Option memory) {
        if (tokenTypes[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        return options[_optionId];
    }

    function getPosition(uint256 _positionId) public view returns (Position memory) {
        if (tokenTypes[_positionId] != TokenType.Position) revert InvalidToken(_positionId);
        return positions[_positionId];
    }

    function getTokenInfo(uint256 _tokenId) external view returns (Info memory info) {
        if (tokenTypes[_tokenId] == TokenType.Option) {
            Option memory o = options[_tokenId];
            info.optionType = o.isCall;
            info.underlyingAsset = o.underlying;
            info.exerciseAsset = o.exercise;
            if (block.timestamp < o.expiry) {
                info.underlyingAmount = o.underlyingAmount;
                info.exerciseAmount = o.exerciseAmount;
            }
        } else if (tokenTypes[_tokenId] == TokenType.Position) {
            Position memory p = positions[_tokenId];
            Option memory o = options[p.optionId];
            info.optionType = o.isCall;
            info.underlyingAsset = o.underlying;
            info.exerciseAsset = o.exercise;
            if (block.timestamp < o.expiry) {
                info.underlyingAmount = o.underlyingAmount * (p.amountWritten - p.amountExercised);
                info.exerciseAmount = o.exerciseAmount * p.amountExercised;
            }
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
        ) revert InvalidAmount();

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
        uint256 existing = optionIds[hash];
        if (existing != 0) return existing;

        uint256 id = nextTokenId++;
        _option.randomSeed = uint256(keccak256(abi.encode(hash, block.prevrandao, block.timestamp)));
        tokenTypes[id] = TokenType.Option;
        options[id] = _option;
        optionIds[hash] = id;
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
        if (tokenTypes[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        Option storage o = options[_optionId];
        if (block.timestamp >= o.expiry) revert ExpiredOption();

        ERC20(o.isCall ? o.underlying : o.exercise).safeTransferFrom(
            msg.sender,
            address(this),
            (o.isCall ? o.underlyingAmount : o.exerciseAmount) * _amount
        );

        positionId = nextTokenId++;
        tokenTypes[positionId] = TokenType.Position;
        positions[positionId] = Position(_optionId, _amount, 0, 0, msg.sender, false);
        unboughtPositionByOptions[_optionId].push(positionId);
        _mint(msg.sender, _optionId, _amount, "");
        _mint(msg.sender, positionId, 1, "");
        emit OptionWritten(msg.sender, positionId, _optionId, _amount);
    }
