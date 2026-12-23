pragma solidity 0.8.11;
import "solmate/tokens/ERC721.sol";
import "./interfaces/ILendWrapper.sol";
import "./interfaces/IERC721.sol";
import "./interfaces/IERC721Receiver.sol";
import "./interfaces/IERC165.sol";

interface ILendWrapperUnderlying {
    function ownerOf(uint256 id) external view returns (address);
    function transferFrom(address from, address to, uint256 id) external;
    function tokenURI(uint256 id) external view returns (string memory);
}

interface ILendWrapperVirtualOwner {
    function virtualOwnerOf(uint256 id) external view returns (address);
    function supportsInterface(bytes4 interfaceID) external view returns (bool);
}

contract LendWrapper is ERC721, ILendWrapper, IERC721Receiver {
    address internal immutable wrappedToken;

    mapping(uint256 => address) public originalOwner;
    mapping(uint256 => LendingDuration) public lendingDurations;

    struct LendingDuration {
        uint256 startTime;
        uint256 endTime;
    }

    event Lent(address indexed lender, address indexed borrower, uint256 indexed tokenId, uint256 startTime, uint256 endTime);
    event Collected(address indexed lender, uint256 indexed tokenId);
    event LendingTerminated(address indexed borrower, uint256 indexed tokenId);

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
        return ILendWrapperUnderlying(wrappedToken).tokenURI(id);
    }

    function canBeCollected(uint256 _tokenId) public view returns (bool) {
        address owner_ = originalOwner[_tokenId];
        require(owner_ != address(0), "Unmanaged Token Id");
        return _managedOwnerAtTime(_tokenId, owner_, block.timestamp) == owner_;
    }

    function virtualOwnerOf(uint256 _tokenId) public view returns (address) {
        return virtualOwnerAtTime(_tokenId, block.timestamp);
    }

    function _managedOwnerAtTime(uint256 _tokenId, address owner_, uint256 _timeToCheck) internal view returns (address) {
        LendingDuration storage d = lendingDurations[_tokenId];
        uint256 endTime = d.endTime;
        if (endTime != 0 && d.startTime <= _timeToCheck && _timeToCheck < endTime) {
            return ownerOf[_tokenId];
        }
        return owner_;
    }

    function virtualOwnerAtTime(uint256 _tokenId, uint256 _timeToCheck) public view returns (address) {
        address owner_ = originalOwner[_tokenId];
        if (owner_ != address(0)) {
            return _managedOwnerAtTime(_tokenId, owner_, _timeToCheck);
        }

        address direct = ILendWrapperUnderlying(wrappedToken).ownerOf(_tokenId);
        if (direct.code.length > 0) {
            try ILendWrapperVirtualOwner(direct).supportsInterface(0x48bbd5ac) returns (bool ok) {
                if (ok) {
                    return ILendWrapperVirtualOwner(direct).virtualOwnerOf(_tokenId);
                }
            } catch {}
        }
        return direct;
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
        LendingDuration storage d = lendingDurations[_tokenId];
        d.startTime = _startTime;
        d.endTime = endTime;

        _mint(_borrower, _tokenId);
        ILendWrapperUnderlying(wrappedToken).transferFrom(msg.sender, address(this), _tokenId);

        emit Lent(msg.sender, _borrower, _tokenId, _startTime, endTime);
    }

    function terminateLending(uint256 _tokenId) external {
        require(msg.sender == ownerOf[_tokenId], "Only borrower can terminate");
        require(block.timestamp < lendingDurations[_tokenId].endTime, "Lending already expired");

        delete lendingDurations[_tokenId];

        emit LendingTerminated(msg.sender, _tokenId);
    }

    function collect(uint256 _tokenId) external {
        address owner_ = originalOwner[_tokenId];
        require(owner_ != address(0), "Unmanaged Token Id");
        require(
            _managedOwnerAtTime(_tokenId, owner_, block.timestamp) == owner_,
            "Token can't be collected"
        );

        originalOwner[_tokenId] = address(0);
        delete lendingDurations[_tokenId];

        _burn(_tokenId);
        ILendWrapperUnderlying(wrappedToken).transferFrom(address(this), owner_, _tokenId);

        emit Collected(owner_, _tokenId);
    }

    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external view override returns (bytes4) {
        require(msg.sender == wrappedToken, "Only supports wrapped");
        return IERC721Receiver.onERC721Received.selector;
    }

    function supportsInterface(bytes4 interfaceID) public pure override returns (bool) {
        return
            interfaceID == 0x01ffc9a7 ||
            interfaceID == 0x80ac58cd ||
            interfaceID == 0x5b5e139f ||
            interfaceID == 0x48bbd5ac;
    }
}
