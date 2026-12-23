pragma solidity >=0.8.13;

import {ERC20} from "@solmate/tokens/ERC20.sol";
import {SafeTransferLib} from "@solmate/utils/SafeTransferLib.sol";
import {ERC1155} from "./interfaces/ERC1155.sol";
import {IVikalpa} from "./interfaces/IVikalpa.sol";

contract Vikalpa is ERC1155, IVikalpa {
    /* -------------------------------------------------------------------------- */
    /*                                   Types                                    */
    /* -------------------------------------------------------------------------- */
    enum TokenType {
        None,
        Option,
        Position
    }

    /* -------------------------------------------------------------------------- */
    /*                                 State vars                                 */
    /* -------------------------------------------------------------------------- */
    uint256 public nextTokenId = 1; // start from 1
    mapping(uint256 => TokenType) public tokenTypes; // tokenId => type
    mapping(bytes32 => uint256) public optionHashToId; // option hash => optionId
    mapping(uint256 => Option) public options; // optionId => Option
    mapping(uint256 => Position) public positions; // positionId => Position

    // public getters required by the spec
    mapping(uint256 => uint256[]) public unboughtPositionByOptions;
    mapping(address => uint256[]) public unexercisedPositionsByAccount;

    /* -------------------------------------------------------------------------- */
    /*                                   Errors                                    */
    /* -------------------------------------------------------------------------- */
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

    /* -------------------------------------------------------------------------- */
    /*                                   Events                                    */
    /* -------------------------------------------------------------------------- */
    event NewOptionCreated(
        uint256 indexed id,
        address underlying,
        address exercise,
        bool isCall,
        uint256 underlyingAmt,
        uint256 exerciseAmt,
        uint256 expiry,
        uint256 exerciseTs
    );
    event OptionWritten(
        address indexed writer,
        uint256 indexed positionId,
        uint256 indexed optionId,
        uint80 amount
    );
    event OptionsBought(address indexed buyer, uint256 indexed optionId, uint80 amount);
    event OptionBoughtFromWriter(
        address indexed buyer,
        address indexed writer,
        uint256 indexed positionId,
        uint256 optionId,
        uint80 amount
    );
    event OptionExercised(address indexed user, uint256 indexed optionId, uint80 amount);
    event OptionLiquidated(address indexed user, uint256 indexed positionId);

    /* -------------------------------------------------------------------------- */
    /*                               Constructor                                  */
    /* -------------------------------------------------------------------------- */
    // No explicit constructor – default from ERC1155 is sufficient.

    /* -------------------------------------------------------------------------- */
    /*                              ERC1155 URI                                   */
    /* -------------------------------------------------------------------------- */
    function uri(uint256) public pure override returns (string memory) {
        return "";
    }

    /* -------------------------------------------------------------------------- */
    /*                               View helpers                                 */
    /* -------------------------------------------------------------------------- */
    function getOption(uint256 _optionId) public view returns (Option memory) {
        return options[_optionId];
    }

    function getPosition(uint256 _positionId) public view returns (Position memory) {
        return positions[_positionId];
    }

    function getTokenInfo(uint256 _tokenId) external view returns (Info memory info) {
        TokenType ttype = tokenTypes[_tokenId];
        if (ttype == TokenType.None) revert InvalidToken(_tokenId);

        if (ttype == TokenType.Option) {
            Option storage opt = options[_tokenId];
            info.isCall = opt.isCall;
            info.underlyingAsset = opt.underlyingAsset;
            info.exerciseAsset = opt.exerciseAsset;
            if (block.timestamp >= opt.expiry) {
                info.underlyingAmount = 0;
                info.exerciseAmount = 0;
            } else {
                info.underlyingAmount = opt.underlyingAmount;
                info.exerciseAmount = opt.exerciseAmount;
            }
        } else {
            // Position
            Position storage pos = positions[_tokenId];
            Option storage opt = options[pos.optionId];
            info.isCall = opt.isCall;
            info.underlyingAsset = opt.underlyingAsset;
            info.exerciseAsset = opt.exerciseAsset;
            if (block.timestamp >= opt.expiry) {
                info.underlyingAmount = 0;
                info.exerciseAmount = 0;
            } else {
                uint256 remainingWritten = pos.amountWritten - pos.amountExercised;
                info.underlyingAmount = opt.underlyingAmount * remainingWritten;
                info.exerciseAmount = opt.exerciseAmount * pos.amountExercised;
            }
        }
    }

    /* -------------------------------------------------------------------------- */
    /*                               Core Functions                               */
    /* -------------------------------------------------------------------------- */
    function newOption(Option memory _option) external returns (uint256) {
        // Validation
        if (_option.expiry < block.timestamp + 1 days) revert ExpiredOption();
        if (_option.underlyingAsset == _option.exerciseAsset)
            revert InvalidAssets(_option.underlyingAsset, _option.exerciseAsset);
        if (_option.expiry < _option.exerciseTimestamp + 1 days)
            revert ExerciseWindowTooShort(_option.exerciseTimestamp, _option.expiry);

        // Check totalSupply of underlying and exercise assets
        if (ERC20(_option.underlyingAsset).totalSupply() < _option.underlyingAmount)
            revert InvalidAmount();
        if (ERC20(_option.exerciseAsset).totalSupply() < _option.exerciseAmount)
            revert InvalidAmount();

        // Compute hash
        bytes32 hash = keccak256(
            abi.encode(
                _option.underlyingAsset,
                _option.exerciseAsset,
                _option.isCall,
                _option.underlyingAmount,
                _option.exerciseAmount,
                _option.premium,
                _option.expiry,
                _option.exerciseTimestamp
            )
        );

        uint256 existingId = optionHashToId[hash];
        if (existingId != 0) {
            return existingId;
        }

        uint256 id = nextTokenId++;
        tokenTypes[id] = TokenType.Option;

        Option memory storedOption = _option;
        storedOption.randomSeed = uint256(hash);
        options[id] = storedOption;

        optionHashToId[hash] = id;

        emit NewOptionCreated(
            id,
            _option.underlyingAsset,
            _option.exerciseAsset,
            _option.isCall,
            _option.underlyingAmount,
            _option.exerciseAmount,
            _option.expiry,
            _option.exerciseTimestamp
        );

        return id;
    }

    function write(uint256 _optionId, uint80 _amount) external returns (uint256 positionId) {
        if (tokenTypes[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        Option storage opt = options[_optionId];
        if (block.timestamp >= opt.expiry) revert ExpiredOption();

        // Collateral transfer
        uint256 collateral = opt.isCall
            ? opt.underlyingAmount * _amount
            : opt.exerciseAmount * _amount;
        address collateralAsset = opt.isCall ? opt.underlyingAsset : opt.exerciseAsset;
        SafeTransferLib.safeTransferFrom(
            ERC20(collateralAsset),
            msg.sender,
            address(this),
            collateral
        );

        // Create position
        positionId = nextTokenId++;
        tokenTypes[positionId] = TokenType.Position;

        Position memory pos = Position({
            optionId: _optionId,
            amountWritten: _amount,
            amountBought: 0,
            amountExercised: 0,
            writer: msg.sender,
            liquidated: false
        });
        positions[positionId] = pos;

        // Register as unbought
        unboughtPositionByOptions[_optionId].push(positionId);

        // Mint tokens
        _mint(msg.sender, _optionId, _amount, "");
        _mint(msg.sender, positionId, 1, "");

        emit OptionWritten(msg.sender, positionId, _optionId, _amount);
    }

    function buy(uint256 _optionId, uint80 _amount) external {
        if (tokenTypes[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        Option storage opt = options[_optionId];
        if (block.timestamp >= opt.expiry) revert ExpiredOption();

        uint256[] storage availablePositions = unboughtPositionByOptions[_optionId];
        if (availablePositions.length == 0) revert NoOption();

        // Transfer premium from buyer to contract
        uint256 totalPremium = opt.premium * _amount;
        SafeTransferLib.safeTransferFrom(
            ERC20(opt.exerciseAsset),
            msg.sender,
            address(this),
            totalPremium
        );

        uint80 remaining = _amount;
        uint256 i = 0;
        while (remaining > 0 && i < availablePositions.length) {
            uint256 posId = availablePositions[i];
            Position storage pos = positions[posId];
            uint80 writable = pos.amountWritten - pos.amountBought;
            if (writable == 0) {
                // Fully bought, remove from list
                _removeUnboughtAt(_optionId, i);
                continue;
            }

            uint80 toBuy = remaining <= writable ? remaining : writable;
            // Update position
            pos.amountBought += toBuy;
            remaining -= toBuy;

            // Transfer option tokens from writer to buyer
            _safeTransferFrom(pos.writer, msg.sender, _optionId, toBuy, "");

            // Record buyer's position exposure
            unexercisedPositionsByAccount[msg.sender].push(posId);

            emit OptionBoughtFromWriter(msg.sender, pos.writer, posId, _optionId, toBuy);

            if (pos.amountBought == pos.amountWritten) {
                // Fully bought – remove
                _removeUnboughtAt(_optionId, i);
                continue; // do not increment i because we swapped a new element into i
            } else {
                i++;
            }
        }

        if (remaining > 0) revert NoOption(); // not enough unbought liquidity

        // Update random seed (simple reseed)
        opt.randomSeed = uint256(keccak256(abi.encode(opt.randomSeed, block.timestamp, msg.sender)));

        emit OptionsBought(msg.sender, _optionId, _amount);
    }

    function exercise(uint256 _optionId, uint80 _amount) external {
        if (tokenTypes[_optionId] != TokenType.Option) revert InvalidToken(_optionId);
        uint256 userBal = balanceOf(msg.sender, _optionId);
        if (userBal < _amount) revert NotEnoughBalance(msg.sender, _optionId);

        Option storage opt = options[_optionId];

        // Early exercise check
        if (block.timestamp < opt.exerciseTimestamp && block.timestamp < opt.expiry) {
            revert EarlyExercise(_optionId, opt.exerciseTimestamp);
        }

        // Expired handling
        if (block.timestamp >= opt.expiry) {
            _burn(msg.sender, _optionId, _amount);
            return;
        }

        // Active exercise
        uint256 totalUnderlying = opt.underlyingAmount * _amount;
        uint256 totalExercise = opt.exerciseAmount * _amount;

        // Update positions' exercised amounts
        uint80 remaining = _amount;
        uint256[] storage userPositions = unexercisedPositionsByAccount[msg.sender];
        for (uint256 i = 0; i < userPositions.length && remaining > 0; ) {
            uint256 posId = userPositions[i];
            Position storage pos = positions[posId];
            if (pos.amountExercised >= pos.amountWritten) {
                // Fully exercised, remove from list
                _removeUserPositionAt(msg.sender, i);
                continue;
            }
            uint80 available = pos.amountWritten - pos.amountExercised;
            uint80 toEx = remaining <= available ? remaining : available;
            pos.amountExercised += toEx;
            remaining -= toEx;

            if (pos.amountExercised == pos.amountWritten) {
                // Fully exercised, remove
                _removeUserPositionAt(msg.sender, i);
                continue;
            } else {
                i++;
            }
        }

        // Transfer assets
        if (opt.isCall) {
            // Caller pays exercise asset, receives underlying
            SafeTransferLib.safeTransferFrom(
                ERC20(opt.exerciseAsset),
                msg.sender,
                address(this),
                totalExercise
            );
            SafeTransferLib.safeTransfer(
                ERC20(opt.underlyingAsset),
                msg.sender,
                totalUnderlying
            );
        } else {
            // Put: Caller pays underlying, receives exercise asset
            SafeTransferLib.safeTransferFrom(
                ERC20(opt.underlyingAsset),
                msg.sender,
                address(this),
                totalUnderlying
            );
            SafeTransferLib.safeTransfer(
                ERC20(opt.exerciseAsset),
                msg.sender,
                totalExercise
            );
        }

        // Burn exercised option tokens
        _burn(msg.sender, _optionId, _amount);

        emit OptionExercised(msg.sender, _optionId, _amount);
    }

    function liquidate(uint256 _positionId) external {
        if (tokenTypes[_positionId] != TokenType.Position) revert InvalidToken(_positionId);
        if (balanceOf(msg.sender, _positionId) != 1) revert NotEnoughBalance(msg.sender, _positionId);

        Position storage pos = positions[_positionId];
        if (pos.liquidated) revert AlreadyLiquidated(_positionId);

        Option storage opt = options[pos.optionId];
        if (block.timestamp < opt.expiry) revert EarlyLiquidation(_positionId, opt.expiry);

        uint256 exercisedExerciseAmt = uint256(pos.amountExercised) * opt.exerciseAmount;
        uint256 remainingUnderlyingAmt = (uint256(pos.amountWritten) - pos.amountExercised) *
            opt.underlyingAmount;

        // Transfer collected premium to writer
        if (pos.amountBought > 0) {
            uint256 premiumCollected = uint256(pos.amountBought) * opt.premium;
            SafeTransferLib.safeTransfer(
                ERC20(opt.exerciseAsset),
                msg.sender,
                premiumCollected
            );
        }

        // Return collateral based on option type
        if (opt.isCall) {
            // Return underlying and any exercised exercise asset
            SafeTransferLib.safeTransfer(
                ERC20(opt.underlyingAsset),
                msg.sender,
                remainingUnderlyingAmt
            );
            SafeTransferLib.safeTransfer(
                ERC20(opt.exerciseAsset),
                msg.sender,
                exercisedExerciseAmt
            );
        } else {
            // Put
            SafeTransferLib.safeTransfer(
                ERC20(opt.underlyingAsset),
                msg.sender,
                exercisedExerciseAmt
            );
            SafeTransferLib.safeTransfer(
                ERC20(opt.exerciseAsset),
                msg.sender,
                remainingUnderlyingAmt
            );
        }

        pos.liquidated = true;
        _burn(msg.sender, _positionId, 1);

        emit OptionLiquidated(msg.sender, _positionId);
    }

    /* -------------------------------------------------------------------------- */
    /*                               Internal Helpers                              */
    /* -------------------------------------------------------------------------- */
    function _removeUnboughtAt(uint256 _optionId, uint256 _index) internal {
        uint256[] storage arr = unboughtPositionByOptions[_optionId];
        uint256 lastIdx = arr.length - 1;
        if (_index != lastIdx) {
            arr[_index] = arr[lastIdx];
        }
        arr.pop();
    }

    function _removeUserPositionAt(address _account, uint256 _index) internal {
        uint256[] storage arr = unexercisedPositionsByAccount[_account];
        uint256 lastIdx = arr.length - 1;
        if (_index != lastIdx) {
            arr[_index] = arr[lastIdx];
        }
        arr.pop();
    }
}
