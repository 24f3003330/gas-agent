// SPDX-License-Identifier: AGPL-3.0-only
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
    event TrancheAdded(
        uint256 indexed poolId,
        bytes16 indexed trancheId,
        address indexed token
    );

    modifier auth() {
        _auth();
        _;
    }

    modifier onlyRouter() {
        _onlyRouter();
        _;
    }

    constructor(address tokenFactory_, address memberlistFactory_) {
        tokenFactory = RestrictedTokenFactoryLike(tokenFactory_);
        memberlistFactory = MemberlistFactoryLike(memberlistFactory_);

        wards[msg.sender] = 1;
        emit Rely(msg.sender);
    }

    function _auth() internal view {
        require(
            wards[msg.sender] == 1,
            "CentrifugeConnector/not-authorized"
        );
    }

    function _onlyRouter() internal view {
        require(
            msg.sender == address(router),
            "CentrifugeConnector/not-the-router"
        );
    }

    function _validTranche(uint64 poolId, bytes16 trancheId)
        internal
        view
        returns (Tranche storage tranche)
    {
        tranche = tranches[poolId][trancheId];
        require(
            tranche.latestPrice != 0,
            "CentrifugeConnector/invalid-pool-or-tranche"
        );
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
        require(
            what == bytes32("router"),
            "CentrifugeConnector/file-unrecognized-param"
        );

        router = RouterLike(data);

        emit File(what, data);
    }

    function addPool(uint64 poolId) external onlyRouter {
        Pool storage pool = pools[poolId];

        pool.poolId = poolId;
        pool.createdAt = block.timestamp;

        emit PoolAdded(poolId);
    }

    function addTranche(
        uint64 poolId,
        bytes16 trancheId,
        string calldata tokenName,
        string calldata tokenSymbol
    ) external onlyRouter {
        require(
            pools[poolId].createdAt != 0,
            "CentrifugeConnector/invalid-pool"
        );

        Tranche storage tranche = tranches[poolId][trancheId];

        tranche.latestPrice = 10**27;

        address token = address(
            tokenFactory.newRestrictedToken(tokenName, tokenSymbol)
        );

        address memberlist = address(memberlistFactory.newMemberlist());

        RestrictedTokenLike(token).depend("memberlist", memberlist);

        tranche.token = token;

        emit TrancheAdded(poolId, trancheId, token);
    }

    function updateTokenPrice(
        uint64 poolId,
        bytes16 trancheId,
        uint256 price
    ) external onlyRouter {
        Tranche storage tranche = _validTranche(poolId, trancheId);

        tranche.latestPrice = price;
        tranche.lastPriceUpdate = block.timestamp;
    }

    function updateMember(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 validUntil
    ) external onlyRouter {
        Tranche storage tranche = _validTranche(poolId, trancheId);

        MemberlistLike(
            address(RestrictedTokenLike(tranche.token).memberlist())
        ).updateMember(user, validUntil);
    }

    function transferTo(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 amount
    ) external onlyRouter {
        RestrictedTokenLike token = RestrictedTokenLike(
            tranches[poolId][trancheId].token
        );

        require(
            token.hasMember(user),
            "CentrifugeConnector/not-a-member"
        );

        token.mint(user, amount);
    }
}
