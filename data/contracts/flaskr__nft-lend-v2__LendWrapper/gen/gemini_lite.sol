pragma solidity 0.8.11;

import "solmate/tokens/ERC721.sol";
import "./interfaces/ILendWrapper.sol";
import "./interfaces/IERC721.sol";
import "./interfaces/IERC721Receiver.sol";
import "./interfaces/IERC165.sol";

contract LendWrapper is ERC721, ILendWrapper, IERC721Receiver {
    address public immutable wrappedToken;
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
        return IERC721(wrappedToken).tokenURI(id);
    }

    function canBeCollected(uint256 _tokenId) public view returns (bool) {
        address orig = originalOwner[_tokenId];
        require(orig != address(0), "Unmanaged Token Id");
        return virtualOwnerAtTime(_tokenId, block.timestamp) == orig;
    }

    function virtualOwnerOf(uint256 _tokenId) public view returns (address) {
        return virtualOwnerAtTime(_tokenId, block.timestamp);
    }

    function virtualOwnerAtTime(uint256 _tokenId, uint256 _timeToCheck) public view returns (address) {
        address orig = originalOwner[_tokenId];
        if (orig != address(0)) {
            LendingDuration memory ld = lendingDurations[_tokenId];
            if (ld.endTime != 0 && ld.startTime <= _timeToCheck && _timeToCheck < ld.endTime) {
                return ownerOf[_tokenId];
            } else {
                return orig;
            }
        } else {
            address directOwner = IERC721(wrappedToken).ownerOf(_tokenId);
            bool isContract = directOwner.code.length > 0;
            if (isContract) {
                try IERC165(directOwner).supportsInterface(0x48bbd5ac) returns (bool supported) {
                    if (supported) {
                        return ILendWrapper(directOwner).virtualOwnerOf(_tokenId);
                    }
                } catch {}
            }
            return directOwner;
        }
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
        lendingDurations[_tokenId] = LendingDuration({
            startTime: _startTime,
            endTime: endTime
        });

        _mint(_borrower, _tokenId);

        IERC721(wrappedToken).safeTransferFrom(msg.sender, address(this), _tokenId);

        emit Lent(msg.sender, _borrower, _tokenId, _startTime, endTime);
    }

    function terminateLending(uint256 _tokenId) external {
        require(msg.sender == ownerOf[_tokenId], "Only borrower can terminate");
        LendingDuration memory ld = lendingDurations[_tokenId];
        require(block.timestamp < ld.endTime, "Lending already expired");

        delete lendingDurations[_tokenId];

        emit LendingTerminated(msg.sender, _tokenId);
    }

    function collect(uint256 _tokenId) external {
        require(canBeCollected(_tokenId), "Token can't be collected");

        address orig = originalOwner[_tokenId];
        delete originalOwner[_tokenId];
        delete lendingDurations[_tokenId];

        _burn(_tokenId);

        IERC721(wrappedToken).safeTransferFrom(address(this), orig, _tokenId);

        emit Collected(orig, _tokenId);
    }

    function onERC721Received(
        address operator,
        address from,
        uint256 tokenId,
        bytes calldata data
    ) external override returns (bytes4) {
        require(msg.sender == wrappedToken, "Only supports wrapped");
        return this.onERC721Received.selector;
    }

    function supportsInterface(bytes4 interfaceID) public pure override returns (bool) {
        return
            interfaceID == 0x01ffc9a7 || // ERC165
            interfaceID == 0x80ac58cd || // ERC721
            interfaceID == 0x5b5e139f || // ERC721Metadata
            interfaceID == 0x48bbd5ac;   // ILendWrapper
    }
}
