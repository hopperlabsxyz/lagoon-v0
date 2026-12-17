// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "forge-std/Test.sol";

import "@src/v1.0.0/ERC7540.sol";
import "@src/v1.0.0/FeeManager.sol";
import "@src/v1.0.0/libraries/AccessableLib.sol";
import "@src/v1.0.0/libraries/FeeLib.sol";
import "@src/v1.0.0/libraries/GuardrailsLib.sol";
import "@src/v1.0.0/libraries/RolesLib.sol";
import "@src/v1.0.0/primitives/Errors.sol";
import "@src/v1.0.0/primitives/Events.sol";
import "@src/v1.0.0/primitives/Struct.sol";
import "@src/v1.0.0/vault/Vault-v1.0.0.sol";

contract VaultHelper is LagoonVault {
    /// @custom:oz-upgrades-unsafe-allow constructor
    // solhint-disable-next-line ignoreConstructors
    constructor(
        bool disable
    ) LagoonVault(disable) {}

    function totalSupply(
        uint256 epochId
    ) public view returns (uint256) {
        ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        // forge-lint: disable-next-line(unsafe-typecast)
        return $.settles[$.epochs[uint40(epochId)].settleId].totalSupply;
    }

    function decimalsOffset() public view returns (uint256) {
        return _decimalsOffset();
    }

    // function previousEpochTotalSupply() public view returns (uint256) {
    //     ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
    //     return $.epochs[$.epochId - 1].totalSupply;
    // }

    /// @notice Returns if the whitelist is activated
    /// @return True if the whitelist is activated, false otherwise
    function isWhitelistActivated() public view returns (bool) {
        return AccessableLib._getAccessableStorage().accessMode == AccessMode.Whitelist;
    }

    function isBlacklistActivated() public view returns (bool) {
        return AccessableLib._getAccessableStorage().accessMode == AccessMode.Blacklist;
    }

    function totalAssets(
        uint256 epochId
    ) public view returns (uint256) {
        ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        // forge-lint: disable-next-line(unsafe-typecast)
        return $.settles[$.epochs[uint40(epochId)].settleId].totalAssets;
    }

    function newTotalAssets() public view returns (uint256) {
        ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        return $.newTotalAssets;
    }

    // function previousEpochTotalAssets() public view returns (uint256) {
    //     ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
    //     return $.epochs[$.epochId - 1].totalAssets;
    // }

    function underlyingDecimals() public view returns (uint256) {
        IERC20Metadata asset = IERC20Metadata(asset());
        return asset.decimals();
    }

    function pricePerShare() public view returns (uint256) {
        return _convertToAssets(1 * 10 ** decimals(), Math.Rounding.Floor);
    }

    function protocolRate() public view returns (uint256) {
        return FeeLib.protocolRate();
    }

    function entryRate() public view returns (uint256) {
        Rates memory _rates = FeeLib.feeRates();
        return _rates.entryRate;
    }

    function exitRate() public view returns (uint256) {
        Rates memory _rates = FeeLib.feeRates();
        return _rates.exitRate;
    }

    function lastDepositEpochIdSettled_debug() public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().lastDepositEpochIdSettled;
    }

    function lastDepositRequestId_debug(
        address controller
    ) public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().lastDepositRequestId[controller];
    }

    // Pending states
    function pendingDeposit() public view returns (uint256) {
        return IERC20(asset()).balanceOf(pendingSilo());
    }

    function pendingRedeem() public view returns (uint256) {
        return balanceOf(pendingSilo());
    }

    /// @notice Returns the state of the vault. It can be Open, Closing, or Closed.
    function state() external view returns (State) {
        return VaultLib._getVaultStorage().state;
    }

    /// @notice Returns the address of the whitelist manager.
    function whitelistManager() public view returns (address) {
        return RolesLib._getRolesStorage().whitelistManager;
    }

    /// @notice Returns the address of the fee receiver.
    function feeReceiver() public view returns (address) {
        return RolesLib._getRolesStorage().feeReceiver;
    }

    // /// @notice Returns the address of protocol fee receiver.
    // function protocolFeeReceiver() public view returns (address) {
    //     return FeeRegistry(RolesLib._getRolesStorage().feeRegistry).protocolFeeReceiver();
    // }

    /// @notice Returns the address of the valuation manager.
    function valuationManager() public view returns (address) {
        return RolesLib._getRolesStorage().valuationManager;
    }

    /// @notice Returns the address of the fee registry.
    function feeRegistry() public view returns (address) {
        return address(RolesLib._getRolesStorage().feeRegistry);
    }

    function redeemSettleId() public view returns (uint256) {
        ERC7540Storage storage $erc7540 = ERC7540Lib._getERC7540Storage();
        return $erc7540.redeemSettleId;
    }

    function depositSettleId() public view returns (uint256) {
        ERC7540Storage storage $erc7540 = ERC7540Lib._getERC7540Storage();
        return $erc7540.depositSettleId;
    }

    function epochSettleId(
        uint40 epochId
    ) public view returns (uint40) {
        return ERC7540Lib._getERC7540Storage().epochs[epochId].settleId;
    }

    function depositEpochId() public view returns (uint40) {
        return ERC7540Lib._getERC7540Storage().depositEpochId;
    }

    function redeemEpochId() public view returns (uint40) {
        return ERC7540Lib._getERC7540Storage().redeemEpochId;
    }

    function totalAssetsExpiration() public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().totalAssetsExpiration;
    }

    function totalAssetsLifespan() public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().totalAssetsLifespan;
    }

    function activateWhitelist() public {
        AccessableLib._getAccessableStorage().accessMode = AccessMode.Whitelist;
    }

    function protocolFeeReceiver() public view returns (address) {
        return RolesLib._getRolesStorage().feeRegistry.protocolFeeReceiver();
    }

    function pendingSilo() public view returns (address) {
        ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        return address($.pendingSilo);
    }

    function lastRedeemRequestId(
        address controller
    ) public view returns (uint40) {
        return ERC7540Lib._getERC7540Storage().lastRedeemRequestId[controller];
    }

    function lastDepositRequestId(
        address controller
    ) public view returns (uint40) {
        return ERC7540Lib._getERC7540Storage().lastDepositRequestId[controller];
    }

    /// @notice the time of the last fee calculation
    function lastFeeTime() public view returns (uint256) {
        return FeeLib._getFeeManagerStorage().lastFeeTime;
    }

    /// @notice value of the high water mark, the highest price per share ever reached
    function highWaterMark() public view returns (uint256) {
        return FeeLib._getFeeManagerStorage().highWaterMark;
    }

    function pendingDeposit(
        uint40 epochId
    ) public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().settles[epochId].pendingAssets;
    }

    function pendingRedeem(
        uint40 epochId
    ) public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().settles[epochId].pendingShares;
    }

    function standbyShares() public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().standbyShares;
    }

    function standbyAssets() public view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().standbyAssets;
    }

    function convertToSharesWithRounding(
        uint256 assets,
        Math.Rounding rounding
    ) public view returns (uint256) {
        return _convertToShares(assets, rounding);
    }

    function convertToSharesRequestIdWithRounding(
        uint256 assets,
        uint40 requestId,
        Math.Rounding rounding
    ) public view returns (uint256) {
        return ERC7540Lib.convertToShares(assets, requestId, rounding);
    }

    function convertToAssetsWithRounding(
        uint256 shares,
        Math.Rounding rounding
    ) public view returns (uint256) {
        return _convertToAssets(shares, rounding);
    }

    function convertToAssetsRequestIdWithRounding(
        uint256 shares,
        uint40 requestId,
        Math.Rounding rounding
    ) public view returns (uint256) {
        return ERC7540Lib.convertToAssets(shares, requestId, rounding);
    }

    function getSettlementEntryFeeRate(
        uint40 requestId
    ) public view returns (uint16) {
        return ERC7540Lib.getSettlementEntryFeeRate(requestId);
    }

    function getSettlementExitFeeRate(
        uint40 requestId
    ) public view returns (uint16) {
        return ERC7540Lib.getSettlementExitFeeRate(requestId);
    }

    function securityCouncil() public view returns (address) {
        return RolesLib._getRolesStorage().securityCouncil;
    }

    function guardrails() public view returns (Guardrails memory) {
        return GuardrailsLib._getGuardrailsManagerStorage().guardrails;
    }

    function accessMode() public view returns (AccessMode) {
        return AccessableLib._getAccessableStorage().accessMode;
    }

    function isBlacklistMode() public view returns (bool) {
        return accessMode() == AccessMode.Blacklist;
    }

    function isWhitelistMode() public view returns (bool) {
        return accessMode() == AccessMode.Whitelist;
    }

    function isSuperOperator(
        address controller,
        address superOperator
    ) public view returns (bool) {
        return RolesLib.isSuperOperator(controller, superOperator);
    }
}

