pragma solidity 0.8.11;

import "solmate/tokens/ERC721.sol";
import "./interfaces/ILendWrapper.sol";
import "./interfaces/IERC721.sol";
import "./interfaces/IERC721Receiver.sol";
import "./interfaces/IERC165.sol";

contract LendWrapper is ERC721, ILendWrapper, IERC721Receiver {
    // ------------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------------
    address private immutable _wrappedToken;

    mapping(uint256 => address) public originalOwner; // public getter
    mapping(uint256 => LendingDuration) public lendingDurations; // public getter

    struct LendingDuration {
        uint256 startTime;
        uint256 endTime;
    }

    // ------------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------------
    event Lent(
        address indexed lender,
        address indexed borrower,
        uint256 indexed tokenId,
        uint256 startTime,
        uint256 endTime
    );
    event Collected(address indexed lender, uint256 indexed tokenId);
    event LendingTerminated(address indexed borrower, uint256 indexed tokenId);

    // ------------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------------
    constructor(
        address _wrappedTokenAddress,
        string memory _name,
        string memory _symbol
    ) ERC721(_name, _symbol) {
        _wrappedToken = _wrappedTokenAddress;
    }

    // ------------------------------------------------------------------------
    // External view
    // ------------------------------------------------------------------------
    function underlyingToken() public view override returns (address) {
        return _wrappedToken;
    }

    function tokenURI(uint256 id) public view override returns (string memory) {
        return IERC721(_wrappedToken).tokenURI(id);
    }

    function canBeCollected(uint256 _tokenId) public view returns (bool) {
        address orig = originalOwner[_tokenId];
        require(orig != address(0), "Unmanaged Token Id");
        return virtualOwnerOf(_tokenId) == orig;
    }

    function virtualOwnerOf(uint256 _tokenId) public view returns (address) {
        return virtualOwnerAtTime(_tokenId, block.timestamp);
    }

    function virtualOwnerAtTime(uint256 _tokenId, uint256 _timeToCheck)
        public
        view
        returns (address)
    {
        address orig = originalOwner[_tokenId];
        if (orig != address(0)) {
            // Managed token
            LendingDuration memory ld = lendingDurations[_tokenId];
            if (
                ld.endTime != 0 &&
                ld.startTime <= _timeToCheck &&
                _timeToCheck < ld.endTime
            ) {
                // Within lending period – virtual owner is the wrapper token holder
                return ownerOf(_tokenId);
            } else {
                // Outside lending period – original owner
                return orig;
            }
        } else {
            // Unmanaged token – query underlying contract
            address directOwner = IERC721(_wrappedToken).ownerOf(_tokenId);
            // If the direct owner is a contract, check for ILendWrapper support
            if (directOwner.code.length > 0) {
                // Check supportsInterface(0x48bbd5ac)
                (bool success, bytes memory result) = directOwner.staticcall(
                    abi.encodeWithSelector(
                        IERC165.supportsInterface.selector,
                        bytes4(0x48bbd5ac)
                    )
                );
                if (success && result.length >= 32) {
                    bool supports = abi.decode(result, (bool));
                    if (supports) {
                        // Call virtualOwnerOf on that contract
                        (bool ok, bytes memory res) = directOwner.staticcall(
                            abi.encodeWithSignature(
                                "virtualOwnerOf(uint256)",
                                _tokenId
                            )
                        );
                        if (ok && res.length >= 32) {
                            return abi.decode(res, (address));
                        }
                    }
                }
            }
            return directOwner;
        }
    }

    // ------------------------------------------------------------------------
    // External actions
    // ------------------------------------------------------------------------
    function lendOut(
        uint256 _tokenId,
        address _borrower,
        uint256 _startTime,
        uint256 _durationInSeconds
    ) external override {
        require(_durationInSeconds > 0, "Duration must > 0");
        uint256 endTime = _startTime + _durationInSeconds;
        require(endTime > block.timestamp, "Lending period expired");

        // Transfer underlying NFT to this contract
        IERC721(_wrappedToken).transferFrom(
            msg.sender,
            address(this),
            _tokenId
        );

        // Record original owner and lending period
        originalOwner[_tokenId] = msg.sender;
        lendingDurations[_tokenId] = LendingDuration({
            startTime: _startTime,
            endTime: endTime
        });

        // Mint wrapper token to borrower
        _mint(_borrower, _tokenId);

        emit Lent(msg.sender, _borrower, _tokenId, _startTime, endTime);
    }

    function terminateLending(uint256 _tokenId) external override {
        require(
            ownerOf(_tokenId) == msg.sender,
            "Only borrower can terminate"
        );
        LendingDuration memory ld = lendingDurations[_tokenId];
        require(
            block.timestamp < ld.endTime,
            "Lending already expired"
        );

        delete lendingDurations[_tokenId];
        emit LendingTerminated(msg.sender, _tokenId);
    }

    function collect(uint256 _tokenId) external override {
        require(canBeCollected(_tokenId), "Token can't be collected");

        address lender = originalOwner[_tokenId];

        // Clean state
        delete originalOwner[_tokenId];
        delete lendingDurations[_tokenId];

        // Burn wrapper token
        _burn(_tokenId);

        // Return underlying NFT to original owner
        IERC721(_wrappedToken).transferFrom(
            address(this),
            lender,
            _tokenId
        );

        emit Collected(lender, _tokenId);
    }

    // ------------------------------------------------------------------------
    // ERC721 Receiver
    // ------------------------------------------------------------------------
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external override returns (bytes4) {
        require(msg.sender == _wrappedToken, "Only supports wrapped");
        return IERC721Receiver.onERC721Received.selector;
    }

    // ------------------------------------------------------------------------
    // ERC165
    // ------------------------------------------------------------------------
    function supportsInterface(bytes4 interfaceID)
        public
        pure
        override
        returns (bool)
    {
        return
            interfaceID == 0x01ffc9a7 || // ERC165
            interfaceID == 0x80ac58cd || // ERC721
            interfaceID == 0x5b5e139f || // ERC721Metadata
            interfaceID == 0x48bbd5ac; // ILendWrapper
    }
}
