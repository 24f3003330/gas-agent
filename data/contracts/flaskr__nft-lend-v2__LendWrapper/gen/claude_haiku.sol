pragma solidity 0.8.11;
import "solmate/tokens/ERC721.sol";
import "./interfaces/ILendWrapper.sol";
import "./interfaces/IERC721.sol";
import "./interfaces/IERC721Receiver.sol";
import "./interfaces/IERC165.sol";

contract LendWrapper is ERC721, ILendWrapper, IERC721Receiver {
    mapping(uint256 => address) public originalOwner;
    mapping(uint256 => LendingDuration) public lendingDurations;

    struct LendingDuration {
        uint256 startTime;
        uint256 endTime;
    }

    event Lent(
        address indexed lender,
        address indexed borrower,
        uint256 indexed tokenId,
        uint256 startTime,
        uint256 endTime
    );
    event Collected(address indexed lender, uint256 indexed tokenId);
    event LendingTerminated(address indexed borrower, uint256 indexed tokenId);

    bytes4 internal constant ILENDWRAPPER_INTERFACE_ID = 0x48bbd5ac;

    address internal immutable wrappedToken;

    constructor(
        address _wrappedTokenAddress,
        string memory _name,
        string memory _symbol
    ) ERC721(_name, _symbol) {
        wrappedToken = _wrappedTokenAddress;
    }

    function underlyingToken() public view override returns (address) {
        return wrappedToken;
    }

    function tokenURI(uint256 id) public view override returns (string memory) {
        (bool success, bytes memory data) = wrappedToken.staticcall(
            abi.encodeWithSignature("tokenURI(uint256)", id)
        );
        if (!success) {
            assembly {
                revert(add(data, 32), mload(data))
            }
        }
        return abi.decode(data, (string));
    }

    function canBeCollected(uint256 _tokenId) public view returns (bool) {
        require(originalOwner[_tokenId] != address(0), "Unmanaged Token Id");
        return _isCollectable(_tokenId);
    }

    function virtualOwnerOf(uint256 _tokenId) public view returns (address) {
        return virtualOwnerAtTime(_tokenId, block.timestamp);
    }

    function virtualOwnerAtTime(uint256 _tokenId, uint256 _timeToCheck) public view returns (address) {
        address original = originalOwner[_tokenId];

        if (original != address(0)) {
            LendingDuration memory duration = lendingDurations[_tokenId];
            if (
                duration.endTime != 0 &&
                duration.startTime <= _timeToCheck &&
                _timeToCheck < duration.endTime
            ) {
                return ownerOf(_tokenId);
            }
            return original;
        }

        address directOwner = IERC721(wrappedToken).ownerOf(_tokenId);
        if (directOwner.code.length != 0 && _supportsLendWrapper(directOwner)) {
            return ILendWrapper(directOwner).virtualOwnerOf(_tokenId);
        }
        return directOwner;
    }

    function lendOut(
        uint256 _tokenId,
        address _borrower,
        uint256 _startTime,
        uint256 _durationInSeconds
    ) external {
        require(_durationInSeconds > 0, "Duration must > 0");
        uint256 endTime = _startTime + _durationInSeconds;
        require(endTime > block.timestamp, "Lending period expired");

        originalOwner[_tokenId] = msg.sender;
        lendingDurations[_tokenId] = LendingDuration({startTime: _startTime, endTime: endTime});

        _mint(_borrower, _tokenId);

        IERC721(wrappedToken).transferFrom(msg.sender, address(this), _tokenId);

        emit Lent(msg.sender, _borrower, _tokenId, _startTime, endTime);
    }

    function terminateLending(uint256 _tokenId) external {
        require(msg.sender == ownerOf(_tokenId), "Only borrower can terminate");
        require(block.timestamp < lendingDurations[_tokenId].endTime, "Lending already expired");

        delete lendingDurations[_tokenId];

        emit LendingTerminated(msg.sender, _tokenId);
    }

    function collect(uint256 _tokenId) external {
        require(_isCollectable(_tokenId), "Token can't be collected");

        address lender = originalOwner[_tokenId];

        delete originalOwner[_tokenId];
        delete lendingDurations[_tokenId];

        _burn(_tokenId);

        IERC721(wrappedToken).transferFrom(address(this), lender, _tokenId);

        emit Collected(lender, _tokenId);
    }

    function onERC721Received(
        address operator,
        address from,
        uint256 tokenId,
        bytes calldata data
    ) external override returns (bytes4) {
        require(msg.sender == wrappedToken, "Only supports wrapped");
        return IERC721Receiver.onERC721Received.selector;
    }

    function supportsInterface(bytes4 interfaceID) public pure override returns (bool) {
        return
            interfaceID == 0x01ffc9a7 || // ERC165
            interfaceID == 0x80ac58cd || // ERC721
            interfaceID == 0x5b5e139f || // ERC721Metadata
            interfaceID == ILENDWRAPPER_INTERFACE_ID; // ILendWrapper
    }

    function _isCollectable(uint256 _tokenId) internal view returns (bool) {
        address original = originalOwner[_tokenId];
        if (original == address(0)) {
            return false;
        }
        return virtualOwnerOf(_tokenId) == original;
    }

    function _supportsLendWrapper(address _target) internal view returns (bool) {
        try IERC165(_target).supportsInterface(ILENDWRAPPER_INTERFACE_ID) returns (bool supported) {
            return supported;
        } catch {
            return false;
        }
    }
}
