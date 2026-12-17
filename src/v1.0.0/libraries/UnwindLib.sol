// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {InvalidLiquidityAccount, InvalidLiquidityBuffer} from "../primitives/Errors.sol";
import {LiquidityAccountUpdated, LiquidityBufferUpdated, PositionUnwound} from "../primitives/Events.sol";
import {UnwindStorage} from "../primitives/UnwindStorage.sol";
import {ERC7540Lib} from "./ERC7540Lib.sol";
import {RolesLib} from "./RolesLib.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

/// @title UnwindLib
/// @notice Lets a sync redeem pull liquidity from the liquidity account's position in a liquidity buffer.
/// @dev The liquidity account is the safe unless the safe picks another one. The buffer shares stay in that
/// account: the vault spends its allowance on them.
library UnwindLib {
    // keccak256(abi.encode(uint256(keccak256("hopper.storage.Unwind")) - 1)) & ~bytes32(uint256(0xff))
    /// @custom:storage-location erc7201:hopper.storage.Unwind
    // solhint-disable-next-line const-name-snakecase
    bytes32 private constant unwindStorage = 0xe43583e9bfc07350d8184c74d6518596d0041135d67f823c9e220acf65584800;

    /// @dev Returns the unwind storage.
    function _getUnwindStorage() internal pure returns (UnwindStorage storage _unwindStorage) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            _unwindStorage.slot := unwindStorage
        }
    }

    /// @notice Sets the liquidity buffer. The zero address disables the unwind.
    /// @param buffer An ERC4626 vault over the vault's underlying asset.
    function setLiquidityBuffer(
        address buffer
    ) public {
        if (buffer != address(0)) _checkLiquidityBuffer(buffer);

        UnwindStorage storage $ = _getUnwindStorage();
        emit LiquidityBufferUpdated(address($.liquidityBuffer), buffer);
        $.liquidityBuffer = IERC4626(buffer);
    }

    /// @notice Sets the account sync redeems are paid from. The zero address restores the default: the safe.
    function setLiquidityAccount(
        address account
    ) public {
        if (account != address(0)) _checkLiquidityAccount(account);

        UnwindStorage storage $ = _getUnwindStorage();
        emit LiquidityAccountUpdated($.liquidityAccount, account);
        $.liquidityAccount = account;
    }

    function _checkLiquidityBuffer(
        address buffer
    ) internal view {
        if (buffer == address(this)) revert InvalidLiquidityBuffer(buffer);
        if (buffer == liquidityAccount()) revert InvalidLiquidityBuffer(buffer);
        if (IERC4626(buffer).asset() != ERC7540Lib.asset()) revert InvalidLiquidityBuffer(buffer);
    }

    function _checkLiquidityAccount(
        address account
    ) internal view {
        if (account == address(this)) revert InvalidLiquidityAccount(account);
        if (account == address(_getUnwindStorage().liquidityBuffer)) revert InvalidLiquidityAccount(account);
        // The pending silo approves the vault on the asset: sync redeems would spend the pending deposits.
        if (account == address(ERC7540Lib._getERC7540Storage().pendingSilo)) revert InvalidLiquidityAccount(account);
    }

    /// @notice The account sync redeems are paid from: the safe unless another one is set.
    function liquidityAccount() internal view returns (address account) {
        account = _getUnwindStorage().liquidityAccount;
        if (account == address(0)) account = RolesLib._getRolesStorage().safe;
    }

    /// @notice Withdraws `missing` assets from the buffer to the liquidity account.
    /// @dev Does nothing when the buffer cannot give them all: the caller's payment then reverts.
    /// @param account The owner of the buffer shares, and the receiver of the assets.
    /// @param missing The assets the account is short of.
    function unwind(
        address account,
        uint256 missing
    ) public {
        IERC4626 buffer = _getUnwindStorage().liquidityBuffer;
        if (address(buffer) == address(0)) return;

        if (missing > buffer.maxWithdraw(account)) return;

        uint256 shares = buffer.withdraw(missing, account, account);
        emit PositionUnwound(address(buffer), account, missing, shares);
    }
}
