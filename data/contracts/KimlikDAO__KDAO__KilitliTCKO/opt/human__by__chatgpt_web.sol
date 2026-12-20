// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "interfaces/Addresses.sol";
import "interfaces/DistroStage.sol";
import "interfaces/IERC20.sol";

contract KilitliTCKO is IERC20 {
    uint256 public override totalSupply;

    mapping(address => uint128[2]) private balances;
    address[] private accounts0;
    address[] private accounts1;

    function name() external pure override returns (string memory) {
        return "KimlikDAO Kilitli Tokeni";
    }

    function symbol() external pure override returns (string memory) {
        return "TCKO-k";
    }

    function decimals() external pure override returns (uint8) {
        return 6;
    }

    function balanceOf(address account)
        external
        view
        override
        returns (uint256)
    {
        unchecked {
            uint128[2] storage balance = balances[account];
            return balance[0] + balance[1];
        }
    }

    function transfer(address to, uint256) external override returns (bool) {
        if (to == address(this)) return unlock(msg.sender);
        return false;
    }

    function transferFrom(
        address,
        address,
        uint256
    ) external pure override returns (bool) {
        return false;
    }

    function allowance(address, address)
        external
        pure
        override
        returns (uint256)
    {
        return 0;
    }

    function approve(address, uint256) external pure override returns (bool) {
        return false;
    }

    function mint(
        address account,
        uint256 amount,
        DistroStage stage
    ) external {
        require(msg.sender == TCKO_ADDR);

        unchecked {
            uint128[2] storage balance = balances[account];

            if (uint256(stage) & 1 == 0) {
                accounts0.push(account);
                balance[0] += uint128(amount);
            } else {
                accounts1.push(account);
                balance[1] += uint128(amount);
            }

            totalSupply += amount;
            emit Transfer(address(this), account, amount);
        }
    }

    function unlock(address account) public returns (bool) {
        unchecked {
            DistroStage stage = HasDistroStage(TCKO_ADDR).distroStage();
            uint128[2] storage balance = balances[account];
            uint256 locked;

            if (
                stage >= DistroStage.DAOSaleEnd &&
                stage != DistroStage.FinalMint
            ) {
                if (stage >= DistroStage.Presale2Unlock) {
                    locked = uint256(balance[0]) + uint256(balance[1]);
                    delete balances[account];
                } else {
                    locked = balance[0];
                    if (locked != 0) delete balance[0];
                }
            } else if (stage >= DistroStage.Presale2Unlock) {
                locked = balance[1];
                if (locked != 0) delete balance[1];
            }

            if (locked == 0) return false;

            emit Transfer(account, address(this), locked);
            totalSupply -= locked;
            IERC20(TCKO_ADDR).transfer(account, locked);

            return true;
        }
    }

    function unlockAllEven() external {
        DistroStage stage = HasDistroStage(TCKO_ADDR).distroStage();

        require(
            stage >= DistroStage.DAOSaleEnd && stage != DistroStage.FinalMint,
            "TCKO-k: Not matured"
        );

        _unlockAll(accounts0, 0);
    }

    function unlockAllOdd() external {
        require(
            HasDistroStage(TCKO_ADDR).distroStage() >=
                DistroStage.Presale2Unlock,
            "TCKO-k: Not matured"
        );

        _unlockAll(accounts1, 1);
    }

    function _unlockAll(address[] storage accounts, uint256 index) private {
        unchecked {
            uint256 length = accounts.length;
            uint256 totalUnlocked;

            for (uint256 i; i < length; ++i) {
                address account = accounts[i];
                uint128[2] storage balance = balances[account];
                uint256 locked = balance[index];

                if (locked != 0) {
                    delete balance[index];

                    emit Transfer(account, address(this), locked);
                    totalUnlocked += locked;

                    IERC20(TCKO_ADDR).transfer(account, locked);
                }
            }

            if (totalUnlocked != 0) {
                totalSupply -= totalUnlocked;
            }
        }
    }

    function selfDestruct() external {
        require(msg.sender == DEV_KASASI);
        require(
            HasDistroStage(TCKO_ADDR).distroStage() == DistroStage.FinalUnlock
        );
        require(totalSupply == 0);

        selfdestruct(DAO_KASASI);
    }

    function rescueToken(IERC20 token) external {
        require(msg.sender == DEV_KASASI);
        require(address(token) != TCKO_ADDR);

        token.transfer(DAO_KASASI, token.balanceOf(address(this)));
    }
}

// Optimization notes:
// - Consolidated batch unlocking into a shared private function.
// - Cached storage references to reduce repeated mapping-slot calculations.
// - Combined balance clearing when both distribution stages are unlocked.
// - Avoided redundant storage writes for zero balances and zero batch totals.
// - Preserved unchecked uint128 arithmetic in balanceOf and mint.
// - Preserved external call ordering and batch totalSupply update timing.
// - No inline assembly introduced.
// Verification limitation: compilation, project tests, and gas benchmarks
// have not been executed; actual gas savings remain unverified.
