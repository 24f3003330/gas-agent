pragma solidity ^0.7.6;
pragma abicoder v2;

import { RestrictedTokenFactoryLike, MemberlistFactoryLike } from "./token/factory.sol";
import { RestrictedTokenLike } from "./token/restricted.sol";
import { MemberlistLike } from "./token/memberlist.sol";
import "forge-std/Test.sol";

interface RouterLike {}

contract CentrifugeConnector is Test {
    RouterLike public router;
    RestrictedTokenFactoryLike public immutable tokenFactory;
    MemberlistFactoryLike public immutable memberlistFactory;

    struct Pool {
        uint64 poolId;
        uint256 createdAt;
    }

    struct Tranche {
        address token;
        uint256 latestPrice;
        uint256 lastPriceUpdate;
    }

    mapping(uint64 => Pool) public pools;
    mapping(uint64 => mapping(bytes16 => Tranche)) public tranches;
    mapping(address => uint256) public wards;

    event Rely(address indexed user);
    event Deny(address indexed user);
    event File(bytes32 indexed what, address data);
    event PoolAdded(uint256 indexed poolId);
    event TrancheAdded(uint256 indexed poolId, bytes16 indexed trancheId, address indexed token);

    modifier auth() {
        require(wards[msg.sender] == 1, "CentrifugeConnector/not-authorized");
        _;
    }

    modifier onlyRouter() {
        require(msg.sender == address(router), "CentrifugeConnector/not-the-router");
        _;
    }

    constructor(address tokenFactory_, address memberlistFactory_) {
        tokenFactory = RestrictedTokenFactoryLike(tokenFactory_);
        memberlistFactory = MemberlistFactoryLike(memberlistFactory_);
        wards[msg.sender] = 1;
        emit Rely(msg.sender);
    }

    function rely(address usr) external auth {
        wards[usr] = 1;
        emit Rely(usr);
    }

    function deny(address usr) external auth {
        wards[usr] = 0;
        emit Deny(usr);
    }

    function file(bytes32 what, address data) external auth {
        if (what == "router") {
            router = RouterLike(data);
        } else {
            revert("CentrifugeConnector/file-unrecognized-param");
        }
        emit File(what, data);
    }

    function addPool(uint64 poolId) public onlyRouter {
        pools[poolId] = Pool({
            poolId: poolId,
            createdAt: block.timestamp
        });
        emit PoolAdded(poolId);
    }

    function addTranche(
        uint64 poolId,
        bytes16 trancheId,
        string memory tokenName,
        string memory tokenSymbol
    ) public onlyRouter {
        require(pools[poolId].createdAt != 0, "CentrifugeConnector/invalid-pool");

        address token = address(tokenFactory.newRestrictedToken(tokenName, tokenSymbol));
        address memberlist = address(memberlistFactory.newMemberlist());
        RestrictedTokenLike(token).depend("memberlist", memberlist);

        tranches[poolId][trancheId] = Tranche({
            token: token,
            latestPrice: 10**27,
            lastPriceUpdate: 0
        });

        emit TrancheAdded(poolId, trancheId, token);
    }

    function updateTokenPrice(
        uint64 poolId,
        bytes16 trancheId,
        uint256 price
    ) public onlyRouter {
        require(tranches[poolId][trancheId].latestPrice != 0, "CentrifugeConnector/invalid-pool-or-tranche");

        tranches[poolId][trancheId].latestPrice = price;
        tranches[poolId][trancheId].lastPriceUpdate = block.timestamp;
    }

    function updateMember(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 validUntil
    ) public onlyRouter {
        require(tranches[poolId][trancheId].latestPrice != 0, "CentrifugeConnector/invalid-pool-or-tranche");

        address token = tranches[poolId][trancheId].token;
        address memberlist = address(RestrictedTokenLike(token).memberlist());
        MemberlistLike(memberlist).updateMember(user, validUntil);
    }

    function transferTo(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 amount
    ) public onlyRouter {
        address token = tranches[poolId][trancheId].token;
        require(RestrictedTokenLike(token).hasMember(user), "CentrifugeConnector/not-a-member");
        RestrictedTokenLike(token).mint(user, amount);
    }
}
