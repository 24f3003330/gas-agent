// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.7.6;
pragma abicoder v2;

import { RestrictedTokenFactoryLike, MemberlistFactoryLike } from "./token/factory.sol";
import { RestrictedTokenLike } from "./token/restricted.sol";
import { MemberlistLike } from "./token/memberlist.sol";
import "forge-std/Test.sol";

interface RouterLike {
}

contract CentrifugeConnector is Test {

    RouterLike public router;
    RestrictedTokenFactoryLike public immutable tokenFactory;
    MemberlistFactoryLike public immutable memberlistFactory;

    // --- Storage ---
    struct Pool {
        uint64 poolId;
        uint256 createdAt;
    }

    struct Tranche {
        address token;
        uint256 latestPrice; // [ray]
        uint256 lastPriceUpdate;
    }

    mapping(uint64 => Pool) public pools;
    mapping(uint64 => mapping(bytes16 => Tranche)) public tranches;
    mapping(address => uint256) public wards;

    // --- Events ---
    event Rely(address indexed user);
    event Deny(address indexed user);
    event File(bytes32 indexed what, address data);
    event PoolAdded(uint256 indexed poolId);
    event TrancheAdded(uint256 indexed poolId, bytes16 indexed trancheId, address indexed token);

    constructor(address tokenFactory_, address memberlistFactory_) {
        tokenFactory = RestrictedTokenFactoryLike(tokenFactory_);
        memberlistFactory = MemberlistFactoryLike(memberlistFactory_);
        wards[msg.sender] = 1;
        emit Rely(msg.sender);
    }

    modifier auth {
        _requireAuth();
        _;
    }

    modifier onlyRouter() {
        _requireRouter();
        _;
    }

    // Shared authorization checks reduce duplicated runtime bytecode.
    function _requireAuth() private view {
        require(
            wards[msg.sender] == 1,
            "CentrifugeConnector/not-authorized"
        );
    }

    function _requireRouter() private view {
        require(
            msg.sender == address(router),
            "CentrifugeConnector/not-the-router"
        );
    }

    // --- Administration ---
    function rely(address usr) external auth {
        wards[usr] = 1;
        emit Rely(usr);
    }

    function deny(address usr) external auth {
        delete wards[usr];
        emit Deny(usr);
    }

    function file(bytes32 what, address data) external auth {
        require(
            what == "router",
            "CentrifugeConnector/file-unrecognized-param"
        );

        router = RouterLike(data);
        emit File(what, data);
    }

    // --- Internal ---
    function addPool(uint64 poolId) public onlyRouter {
        Pool storage pool = pools[poolId];

        pool.poolId = poolId;
        pool.createdAt = block.timestamp;

        emit PoolAdded(poolId);
    }

    function addTranche(
        uint64 poolId,
        bytes16 trancheId,
        string memory tokenName,
        string memory tokenSymbol
    ) public onlyRouter {
        require(
            pools[poolId].createdAt != 0,
            "CentrifugeConnector/invalid-pool"
        );

        Tranche storage tranche = tranches[poolId][trancheId];
        tranche.latestPrice = 1e27;

        address token = tokenFactory.newRestrictedToken(
            tokenName,
            tokenSymbol
        );

        tranche.token = token;

        RestrictedTokenLike(token).depend(
            "memberlist",
            memberlistFactory.newMemberlist()
        );

        emit TrancheAdded(poolId, trancheId, token);
    }

    function _requireValidTranche(Tranche storage tranche) private view {
        require(
            tranche.latestPrice != 0,
            "CentrifugeConnector/invalid-pool-or-tranche"
        );
    }

    function updateTokenPrice(
        uint64 poolId,
        bytes16 trancheId,
        uint256 price
    ) public onlyRouter {
        Tranche storage tranche = tranches[poolId][trancheId];

        _requireValidTranche(tranche);

        tranche.latestPrice = price;
        tranche.lastPriceUpdate = block.timestamp;
    }

    function updateMember(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 validUntil
    ) public onlyRouter {
        Tranche storage tranche = tranches[poolId][trancheId];

        _requireValidTranche(tranche);

        MemberlistLike(
            RestrictedTokenLike(tranche.token).memberlist()
        ).updateMember(user, validUntil);
    }

    function transferTo(
        uint64 poolId,
        bytes16 trancheId,
        address user,
        uint256 amount
    ) public onlyRouter {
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

// Optimization notes:
// - Consolidated repeated authorization and validation checks.
// - Replaced unsigned greater-than-zero comparisons with nonzero checks.
// - Simplified zero-value storage assignment and constant expressions.
// - Removed unnecessary intermediate local variables.
// - Preserved storage layout, public interfaces, revert messages,
//   events, and external call ordering.
// - No inline assembly introduced.
// - Compilation, behavioral equivalence, and actual gas savings
//   have not been verified against the project's test suite.
// - Net gas savings depend on compiler optimization and inlining.
