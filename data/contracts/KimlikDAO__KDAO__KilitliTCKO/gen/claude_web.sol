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
            return
                uint256(balances[account][0]) + uint256(balances[account][1]);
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
            if (uint256(stage) % 2 == 0) {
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
        DistroStage stage = IDistroStage(TCKO_ADDR).distroStage();
        uint256 locked = 0;
        unchecked {
            if (stage >= DistroStage.DAOSaleEnd && stage != DistroStage.FinalMint) {
                locked += balances[account][0];
                balances[account][0] = 0;
            }
            if (stage >= DistroStage.Presale2Unlock) {
                locked += balances[account][1];
                balances[account][1] = 0;
            }
            if (locked > 0) {
                totalSupply -= locked;
                IERC20(TCKO_ADDR).transfer(account, locked);
                emit Transfer(account, address(this), locked);
                return true;
            }
        }
        return false;
    }

    function unlockAllEven() external {
        DistroStage stage = IDistroStage(TCKO_ADDR).distroStage();
        require(
            stage >= DistroStage.DAOSaleEnd && stage != DistroStage.FinalMint,
            "TCKO-k: Not matured"
        );
        uint256 total = 0;
        uint256 len = accounts0.length;
        unchecked {
            for (uint256 i = 0; i < len; ++i) {
                address account = accounts0[i];
                uint256 locked = balances[account][0];
                if (locked > 0) {
                    balances[account][0] = 0;
                    total += locked;
                    IERC20(TCKO_ADDR).transfer(account, locked);
                    emit Transfer(account, address(this), locked);
                }
            }
            totalSupply -= total;
        }
    }

    function unlockAllOdd() external {
        DistroStage stage = IDistroStage(TCKO_ADDR).distroStage();
        require(stage >= DistroStage.Presale2Unlock, "TCKO-k: Not matured");
        uint256 total = 0;
        uint256 len = accounts1.length;
        unchecked {
            for (uint256 i = 0; i < len; ++i) {
                address account = accounts1[i];
                uint256 locked = balances[account][1];
                if (locked > 0) {
                    balances[account][1] = 0;
                    total += locked;
                    IERC20(TCKO_ADDR).transfer(account, locked);
                    emit Transfer(account, address(this), locked);
                }
            }
            totalSupply -= total;
        }
    }

    function selfDestruct() external {
        require(msg.sender == DEV_KASASI);
        require(IDistroStage(TCKO_ADDR).distroStage() == DistroStage.FinalUnlock);
        require(totalSupply == 0);
        selfdestruct(payable(DAO_KASASI));
    }

    function rescueToken(IERC20 token) external {
        require(msg.sender == DEV_KASASI);
        require(address(token) != TCKO_ADDR);
        token.transfer(DAO_KASASI, token.balanceOf(address(this)));
    }
}
