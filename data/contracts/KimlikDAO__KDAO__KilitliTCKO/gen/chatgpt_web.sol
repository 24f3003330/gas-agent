// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "interfaces/Addresses.sol";
import "interfaces/DistroStage.sol";
import "interfaces/IERC20.sol";

interface IKilitliTCKOUnderlying {
    function distroStage() external view returns (DistroStage);
}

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
        uint128[2] storage balance = balances[account];

        unchecked {
            return uint256(balance[0]) + uint256(balance[1]);
        }
    }

    function transfer(address to, uint256)
        external
        override
        returns (bool)
    {
        return to == address(this) && unlock(msg.sender);
    }

    function transferFrom(address, address, uint256)
        external
        pure
        override
        returns (bool)
    {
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

    function approve(address, uint256)
        external
        pure
        override
        returns (bool)
    {
        return false;
    }

    function mint(
        address account,
        uint256 amount,
        DistroStage stage
    ) external {
        require(msg.sender == TCKO_ADDR);

        unchecked {
            if ((uint256(stage) & 1) == 0) {
                accounts0.push(account);
                balances[account][0] += uint128(amount);
            } else {
                accounts1.push(account);
                balances[account][1] += uint128(amount);
            }

            totalSupply += amount;
        }

        emit Transfer(address(this), account, amount);
    }

    function unlock(address account) public returns (bool) {
        DistroStage stage =
            IKilitliTCKOUnderlying(TCKO_ADDR).distroStage();

        uint128[2] storage balance = balances[account];
        uint256 locked;

        unchecked {
            if (
                stage >= DistroStage.DAOSaleEnd &&
                stage != DistroStage.FinalMint
            ) {
                locked = uint256(balance[0]);
                balance[0] = 0;
            }

            if (stage >= DistroStage.Presale2Unlock) {
                locked += uint256(balance[1]);
                balance[1] = 0;
            }

            if (locked == 0) {
                return false;
            }

            totalSupply -= locked;
        }

        IERC20(TCKO_ADDR).transfer(account, locked);
        emit Transfer(account, address(this), locked);

        return true;
    }

    function unlockAllEven() external {
        DistroStage stage =
            IKilitliTCKOUnderlying(TCKO_ADDR).distroStage();

        require(
            stage >= DistroStage.DAOSaleEnd &&
            stage != DistroStage.FinalMint,
            "TCKO-k: Not matured"
        );

        _unlockAll(accounts0, 0);
    }

    function unlockAllOdd() external {
        require(
            IKilitliTCKOUnderlying(TCKO_ADDR).distroStage() >=
                DistroStage.Presale2Unlock,
            "TCKO-k: Not matured"
        );

        _unlockAll(accounts1, 1);
    }

    function _unlockAll(
        address[] storage accounts,
        uint256 bucket
    ) private {
        uint256 totalUnlocked;

        unchecked {
            for (uint256 i; i < accounts.length; ++i) {
                address account = accounts[i];
                uint128[2] storage balance = balances[account];
                uint256 locked = uint256(balance[bucket]);

                if (locked != 0) {
                    balance[bucket] = 0;
                    totalUnlocked += locked;

                    IERC20(TCKO_ADDR).transfer(account, locked);
                    emit Transfer(account, address(this), locked);
                }
            }

            totalSupply -= totalUnlocked;
        }
    }

    function selfDestruct() external {
        require(msg.sender == DEV_KASASI);

        require(
            IKilitliTCKOUnderlying(TCKO_ADDR).distroStage() ==
                DistroStage.FinalUnlock
        );

        require(totalSupply == 0);

        // Actual code deletion depends on the chain's SELFDESTRUCT semantics.
        selfdestruct(payable(DAO_KASASI));
    }

    function rescueToken(IERC20 token) external {
        require(msg.sender == DEV_KASASI);
        require(address(token) != TCKO_ADDR);

        token.transfer(
            DAO_KASASI,
            token.balanceOf(address(this))
        );
    }
}
