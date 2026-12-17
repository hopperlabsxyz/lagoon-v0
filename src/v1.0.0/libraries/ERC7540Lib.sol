// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {ERC7540} from "../ERC7540.sol";
import {FeeLib} from "../FeeManager.sol";
import {IERC7540Deposit} from "../interfaces/IERC7540Deposit.sol";
import {RolesLib} from "./RolesLib.sol";
import {VaultLib} from "./VaultLib.sol";

import {FeeType, SettleMode, State, SyncMode} from "../primitives/Enums.sol";
import {
    AddressNotAllowed,
    AsyncOnly,
    BelowMinDeposit,
    CantDepositNativeToken,
    ERC7540InvalidOperator,
    InsufficientSafeAssets,
    InvalidReferenceTimestamp,
    LossExceedsTotalAssets,
    ManualClaimRequired,
    MaxCapReached,
    NewTotalAssetsMissing,
    NoFrozenEpoch,
    OnlyOneRequestAllowed,
    PickExceedsStandby,
    PickNotFrozen,
    PicksNotAllowed,
    PicksNotSorted,
    RequestIdNotClaimable,
    RequestNotCancelable,
    TotalAssetsProposalWithReferenceMissing,
    TransfersDisabled,
    WrongNewTotalAssets,
    WrongTotalAssetsProposalWithReference,
    ZeroPick
} from "../primitives/Errors.sol";
import {
    AsyncOnlyActivated,
    DepositCherryPickModeUpdated,
    DepositRequestCanceled,
    DepositRequestPicked,
    NewTotalAssetsUpdated,
    RedeemCherryPickModeUpdated,
    RedeemRequestCanceled,
    RedeemRequestPicked,
    Referral,
    RequestsFrozen,
    SettleDeposit,
    SettleRedeem,
    StandbyAssetsPicked,
    StandbyDepositRequest,
    StandbyRedeemRequest,
    StandbySharesPicked,
    SubAccountOwnerRegistered,
    SyncModeUpdated,
    TotalAssetsExpirationUpdated,
    TotalAssetsLifespanUpdated,
    TotalAssetsProposedWithReference,
    TotalAssetsUpdated
} from "../primitives/Events.sol";
import {DepositPick, RedeemPick, SettleData} from "../primitives/Struct.sol";
import {AccessableLib} from "./AccessableLib.sol";
import {PausableLib} from "./PausableLib.sol";
import {IERC165} from "@openzeppelin/contracts/interfaces/IERC165.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

interface Vault {
    function safe() external view returns (address);
}

library ERC7540Lib {
    using Math for uint256;
    using SafeERC20 for IERC20;

    // keccak256(abi.encode(uint256(keccak256("hopper.storage.ERC7540")) - 1)) & ~bytes32(uint256(0xff));
    /// @custom:storage-location erc7201:hopper.storage.ERC7540
    // solhint-disable-next-line const-name-snakecase
    bytes32 private constant erc7540Storage = 0x5c74d456014b1c0eb4368d944667a568313858a3029a650ff0cb7b56f8b57a00;

    /// @dev Request id of the redeem standby pool, unreachable by any epoch id: even, so never a deposit id, and
    /// redeem ids grow by 2 per valuation proposal, so they cannot climb to it.
    uint40 internal constant STANDBY_REDEEM_ID = type(uint40).max - 1;

    /// @dev Request id of the deposit standby pool, unreachable by any epoch id: odd, so never a redeem id, and
    /// deposit ids grow by 2 per valuation proposal, so they cannot climb to it.
    uint40 internal constant STANDBY_DEPOSIT_ID = type(uint40).max;

    /// @notice Returns the ERC7540 storage struct.
    /// @return _erc7540Storage The ERC7540 storage struct.
    function _getERC7540Storage() internal pure returns (ERC7540.ERC7540Storage storage _erc7540Storage) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            _erc7540Storage.slot := erc7540Storage
        }
    }

    /// @dev Checks if an address is an operator or super operator for a controller
    /// @param controller The controller address
    /// @param operator The address to check
    /// @return True if the address is an operator or super operator
    function _isOperatorOrSuperOperator(
        address controller,
        address operator
    ) internal view returns (bool) {
        return _isOperator(controller, operator) || _isSuperOperator(controller, operator);
    }

    /// @dev Checks if an address is an operator for a controller, by approval or as the owner of a sub-account
    /// @param controller The controller address
    /// @param operator The address to check
    /// @return True if the address is an operator
    function _isOperator(
        address controller,
        address operator
    ) internal view returns (bool) {
        return
            _getERC7540Storage().isOperator[controller][operator] || AccessableLib.isSubAccountOf(controller, operator);
    }

    /// @dev Returns who the vault pays for `controller`: the owner of its prefix if one is recorded, else itself.
    function _payee(
        address controller
    ) internal view returns (address payee) {
        payee = _getERC7540Storage().prefixOwner[uint160(controller) >> AccessableLib.ACCOUNT_ID_OFFSET];
        if (payee == address(0)) payee = controller;
    }

    /// @dev Returns the payee of `controller`, reverting if it is not allowed.
    function _allowedPayee(
        address controller
    ) internal view returns (address payee) {
        payee = _payee(controller);
        if (!AccessableLib.isAllowed(payee)) revert AddressNotAllowed(payee);
    }

    /// @notice Records msg.sender as the owner of the prefix of `controller` if it is its sub-account.
    /// @param controller The controller of the request.
    /// @return payee Who the vault pays for `controller`.
    function registerSubAccount(
        address controller
    ) public returns (address payee) {
        uint160 prefix = uint160(controller) >> AccessableLib.ACCOUNT_ID_OFFSET;
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (
            controller != msg.sender && $.prefixOwner[prefix] == address(0)
                && AccessableLib.isSubAccountOf(controller, msg.sender)
        ) {
            $.prefixOwner[prefix] = msg.sender;
            emit SubAccountOwnerRegistered(msg.sender);
        }
        return _payee(controller);
    }

    /// @dev Checks if an address is the super operator for a controller
    /// @param controller The controller address
    /// @param superOperator The address to check
    /// @return True if the address is the super operator
    function _isSuperOperator(
        address controller,
        address superOperator
    ) internal view returns (bool) {
        return RolesLib.isSuperOperator(controller, superOperator);
    }

    /// @dev Reverts if msg.sender is not the controller, an operator, or the super operator
    /// @param controller The controller address to check against
    function _onlyOperatorOrSuperOperator(
        address controller
    ) internal view {
        // Include super operator
        if (controller != msg.sender && !_isOperatorOrSuperOperator(controller, msg.sender)) {
            revert ERC7540InvalidOperator();
        }
    }

    /// @dev Reverts if msg.sender is not the controller or an operator (excludes super operator)
    /// @param controller The controller address to check against
    function _onlyOperator(
        address controller
    ) internal view {
        // Exclude super operator
        if (controller != msg.sender && !_isOperator(controller, msg.sender)) {
            revert ERC7540InvalidOperator();
        }
    }

    /// @notice Updates the totalAssets variable with the newTotalAssets variable
    /// @dev Reverts if newTotalAssets has not been set or if the provided value doesn't match
    /// @param _newTotalAssets The expected new total assets value (must match the stored newTotalAssets)
    function updateTotalAssets(
        uint256 _newTotalAssets
    ) public {
        PausableLib.requireNotPaused();
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        uint256 newTotalAssets = $.newTotalAssets;
        if (
            newTotalAssets == type(uint256).max // it means newTotalAssets has not been updated
        ) revert NewTotalAssetsMissing();

        if (_newTotalAssets != newTotalAssets) {
            revert WrongNewTotalAssets();
        }

        $.totalAssets = newTotalAssets;
        $.newTotalAssets = type(uint256).max; // by setting it to max, we ensure that it is not called again

        // If the vault has been set to async-only, we never make totalAssets valid again.
        if (!$.isAsyncOnly) {
            uint128 oldExpiration = $.totalAssetsExpiration;
            uint128 newExpiration = uint128(block.timestamp) + $.totalAssetsLifespan;
            $.totalAssetsExpiration = newExpiration;
            emit TotalAssetsExpirationUpdated(oldExpiration, newExpiration);
        }
        emit TotalAssetsUpdated(newTotalAssets);
    }

    /// @notice Update newTotalAssets variable in order to update totalAssets.
    /// @param _newTotalAssets The new total assets of the vault.
    function updateNewTotalAssets(
        uint256 _newTotalAssets
    ) public {
        _freezePendingRequests();
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        // the latest proposal wins
        $.isTotalAssetsProposedWithReference = false;
        $.newTotalAssets = _newTotalAssets;

        emit NewTotalAssetsUpdated(_newTotalAssets);
    }

    /// @notice Proposes a new valuation as total assets measured when the vault held `referenceTotalAssets`.
    /// @dev Sync operations stay open until the settlement.
    function proposeTotalAssetsWithReference(
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets,
        uint256 referenceTimestamp
    ) public {
        // a settlement since the reference makes it stale; one in the same second cannot be told apart
        if (referenceTimestamp <= FeeLib._getFeeManagerStorage().lastFeeTime || referenceTimestamp > block.timestamp) {
            revert InvalidReferenceTimestamp();
        }
        _freezePendingRequests();
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        // the latest proposal wins
        if ($.newTotalAssets != type(uint256).max) $.newTotalAssets = type(uint256).max;
        $.referenceTotalAssets = referenceTotalAssets;
        $.proposedTotalAssetsWithReference = _newTotalAssets;
        $.isTotalAssetsProposedWithReference = true;

        emit TotalAssetsProposedWithReference(referenceTotalAssets, _newTotalAssets);
    }

    /// @notice Turns the pending referenced proposal into a pending total assets value.
    /// @dev The caller then settles the returned value with `settle` or `VaultLib.close`, in the same call.
    /// @return applied The current total assets plus the proposed change.
    function proposalWithReferenceToNewTotalAssets(
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets
    ) public returns (uint256 applied) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (!$.isTotalAssetsProposedWithReference) revert TotalAssetsProposalWithReferenceMissing();
        if (referenceTotalAssets != $.referenceTotalAssets || _newTotalAssets != $.proposedTotalAssetsWithReference) {
            revert WrongTotalAssetsProposalWithReference();
        }

        applied = _appliedTotalAssets($.totalAssets, referenceTotalAssets, _newTotalAssets);
        $.isTotalAssetsProposedWithReference = false;
        $.newTotalAssets = applied;

        emit NewTotalAssetsUpdated(applied);
    }

    /// @dev `_totalAssets` plus the change measured since the reference. `_totalAssets` is the current value, which
    /// already holds what was deposited and redeemed in sync since.
    function _appliedTotalAssets(
        uint256 _totalAssets,
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets
    ) internal pure returns (uint256 applied) {
        // add before subtracting: on a loss the change (new - reference) is negative, which a uint cannot hold
        applied = _totalAssets + _newTotalAssets;
        if (applied < referenceTotalAssets) revert LossExceedsTotalAssets();
        applied -= referenceTotalAssets;
    }

    /// @dev Freezes the pending deposit and redeem requests into their epochs. Runs at every valuation proposal.
    function _freezePendingRequests() internal {
        PausableLib.requireNotPaused();
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        $.epochs[$.depositEpochId].settleId = $.depositSettleId;
        $.epochs[$.redeemEpochId].settleId = $.redeemSettleId;

        address _pendingSilo = address($.pendingSilo);
        uint256 siloAssets = IERC20(asset()).balanceOf(_pendingSilo);
        uint256 standbyAssets = $.standbyAssets;
        // no underflow: only a cancel, a pick or close takes standby assets out, each lowering standbyAssets; the silo
        // has no code to move assets, and only the vault holds an allowance on them
        uint256 regularPendingAssets = siloAssets - standbyAssets;
        uint256 siloShares = IERC20(address(this)).balanceOf(_pendingSilo);
        uint256 standbyShares = $.standbyShares;
        // no underflow: only a cancel or a pick takes standby shares out, both lowering standbyShares; the silo has
        // no code to move shares, grants no allowance, and the super operator can't transfer shares from it
        uint256 regularPendingShares = siloShares - standbyShares;

        // standby assets sit in the silo, so a non-empty standby pool also freezes an epoch for picks to join
        if (siloAssets != 0) {
            $.depositEpochId += 2;
            $.settles[$.depositSettleId].pendingAssets = regularPendingAssets;
        }
        // standby shares sit in the silo, so a non-empty standby pool also freezes an epoch for picks to join
        if (siloShares != 0) {
            $.redeemEpochId += 2;
            $.settles[$.redeemSettleId].pendingShares = regularPendingShares;
        }
        emit RequestsFrozen($.depositEpochId, $.redeemEpochId);
    }

    /// @notice Updates the lifespan duration for total assets validity
    /// @dev Reverts if the vault is in async-only mode since totalAssets is never valid in that mode
    /// @param lifespan The new lifespan duration in seconds
    function updateTotalAssetsLifespan(
        uint128 lifespan
    ) public {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        // When the vault is configured as async-only, totalAssets are never valid again,
        // so updating the lifespan has no effect and is therefore blocked.
        if ($.isAsyncOnly) {
            revert AsyncOnly();
        }

        uint128 oldLifespan = $.totalAssetsLifespan;
        $.totalAssetsLifespan = lifespan;
        emit TotalAssetsLifespanUpdated(oldLifespan, lifespan);
    }

    /// @notice Permanently disables synchronous behavior for the vault.
    /// @dev This sets the vault in async-only mode by making totalAssets permanently invalid.
    ///      It also sets sync mode to None.
    ///      It resets both totalAssetsExpiration and totalAssetsLifespan to zero.
    ///      This mode is irreversible.
    function setAsyncOnly() public {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        $.isAsyncOnly = true;
        uint128 oldExpiration = $.totalAssetsExpiration;
        $.totalAssetsExpiration = 0;
        $.totalAssetsLifespan = 0;
        SyncMode oldMode = $.syncMode;
        $.syncMode = SyncMode.None;

        emit TotalAssetsExpirationUpdated(oldExpiration, 0);
        emit SyncModeUpdated(oldMode, SyncMode.None);
        emit AsyncOnlyActivated();
    }

    /// @notice Updates the sync mode for the vault.
    /// @param _mode The new sync mode.
    /// @dev Reverts if the vault is in async-only mode.
    function setSyncMode(
        SyncMode _mode
    ) public {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        if ($.isAsyncOnly) revert AsyncOnly();

        SyncMode oldMode = $.syncMode;
        $.syncMode = _mode;

        emit SyncModeUpdated(oldMode, _mode);
    }

    /// @notice Switches the redeem cherry-pick mode on or off. Switching it on requires an open vault.
    /// @param enabled The new mode.
    function setRedeemCherryPickMode(
        bool enabled
    ) public {
        if (enabled) VaultLib._onlyOpen();
        _getERC7540Storage().redeemCherryPick = enabled;
        emit RedeemCherryPickModeUpdated(enabled);
    }

    /// @notice Switches the deposit cherry-pick mode on or off. Switching it on requires an open vault.
    /// @param enabled The new mode.
    function setDepositCherryPickMode(
        bool enabled
    ) public {
        if (enabled) VaultLib._onlyOpen();
        _getERC7540Storage().depositCherryPick = enabled;
        emit DepositCherryPickModeUpdated(enabled);
    }

    /// @dev Returns the decimals offset used in share/asset conversions to mitigate inflation attacks
    /// @return The decimals offset value
    function decimalsOffset() internal view returns (uint8) {
        return _getERC7540Storage().decimalsOffset;
    }

    /// @notice Convert shares to assets for a specific epoch/request.
    /// @param shares The shares to convert.
    /// @param requestId The request ID at which the conversion should be done.
    /// @param rounding The rounding method.
    /// @return The corresponding assets.
    function convertToAssets(
        uint256 shares,
        uint40 requestId,
        Math.Rounding rounding
    ) public view returns (uint256) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        // cache
        uint40 settleId = $.epochs[requestId].settleId;

        uint256 _totalAssets = $.settles[settleId].totalAssets + 1;
        uint256 _totalSupply = $.settles[settleId].totalSupply + 10 ** decimalsOffset();

        return shares.mulDiv(_totalAssets, _totalSupply, rounding);
    }

    /// @dev Converts assets to shares for a specific epoch.
    /// @param assets The assets to convert.
    /// @param requestId The request ID.
    /// @param rounding The rounding method.
    /// @return The corresponding shares.
    function convertToShares(
        uint256 assets,
        uint40 requestId,
        Math.Rounding rounding
    ) public view returns (uint256) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        // cache
        uint40 settleId = $.epochs[requestId].settleId;

        uint256 _totalAssets = $.settles[settleId].totalAssets + 1;
        uint256 _totalSupply = $.settles[settleId].totalSupply + 10 ** decimalsOffset();

        return assets.mulDiv(_totalSupply, _totalAssets, rounding);
    }

    /// @notice Returns the maximum amount of assets that a controller can withdraw
    /// @dev Accounts for exit fees and considers both claimable redeem requests and closed vault state
    /// @param controller The address to check the max withdrawable amount for
    /// @return assets The maximum amount of assets that can be withdrawn
    function maxWithdraw(
        address controller
    ) public view returns (uint256 assets) {
        if (Pausable(address(this)).paused()) return 0;
        uint256 shares = claimableRedeemRequest(0, controller);
        if (shares == 0 && VaultLib._getVaultStorage().state == State.Closed) {
            uint256 controllerShares = IERC20(address(this)).balanceOf(controller);
            uint256 _exitFeeShares = FeeLib.computeFee(controllerShares, FeeLib.feeRates().exitRate);
            return IERC4626(address(this)).convertToAssets(controllerShares - _exitFeeShares);
        }
        uint40 lastRedeemId = ERC7540Lib._getERC7540Storage().lastRedeemRequestId[controller];
        // introduced in v0.6.0
        // we need to take into account the exit fee to compute the assets
        uint256 exitFeeShares = FeeLib.computeFee(shares, getSettlementExitFeeRate(lastRedeemId));
        assets = ERC7540(address(this)).convertToAssets(shares - exitFeeShares, lastRedeemId);

        return assets;
    }

    /// @notice Reverts if depositing the given assets would exceed the vault's max cap
    /// @param assets The amount of assets being deposited
    function _onlyUnderMaxCap(
        uint256 assets
    ) public view {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        uint256 siloAssetsBalance = IERC20(asset()).balanceOf(address($.pendingSilo));

        if (IERC4626(address(this)).totalAssets() + assets + siloAssetsBalance > $.maxCap) {
            revert MaxCapReached();
        }
    }

    /// @notice Returns the pending redeem request for a controller.
    /// @param requestId The request ID.
    /// @param controller The controller.
    /// @return shares The shares that are waiting to be settled.
    function pendingRedeemRequest(
        uint256 requestId,
        address controller
    ) public view returns (uint256 shares) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (requestId == 0) {
            requestId = $.lastRedeemRequestId[controller];
        }
        if (!_isRedeemClaimable(requestId)) {
            // forge-lint: disable-next-line(unsafe-typecast)
            return $.epochs[uint40(requestId)].redeemRequest[controller];
        }
    }

    /// @notice Returns the claimable redeem request for a controller for a specific request ID.
    /// @param requestId The request ID.
    /// @param controller The controller.
    /// @return shares The shares that can be redeemed.
    function claimableRedeemRequest(
        uint256 requestId,
        address controller
    ) public view returns (uint256 shares) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (requestId == 0) requestId = $.lastRedeemRequestId[controller];
        if (_isRedeemClaimable(requestId)) {
            // forge-lint: disable-next-line(unsafe-typecast)
            return $.epochs[uint40(requestId)].redeemRequest[controller];
        }
    }

    /// @notice Returns the amount of assets that are pending to be deposited for a controller. For a specific request
    /// ID.
    /// @param requestId The request ID.
    /// @param controller The controller.
    /// @return assets The assets that are waiting to be settled.
    function pendingDepositRequest(
        uint256 requestId,
        address controller
    ) public view returns (uint256 assets) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (requestId == 0) requestId = $.lastDepositRequestId[controller];
        if (!_isDepositClaimable(requestId)) {
            // forge-lint: disable-next-line(unsafe-typecast)
            return $.epochs[uint40(requestId)].depositRequest[controller];
        }
    }

    /// @notice Returns the claimable deposit request for a controller for a specific request ID.
    /// @param requestId The request ID.
    /// @param controller The controller.
    /// @return assets The assets that can be claimed.
    function claimableDepositRequest(
        uint256 requestId,
        address controller
    ) public view returns (uint256 assets) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (requestId == 0) requestId = $.lastDepositRequestId[controller];
        if (_isDepositClaimable(requestId)) {
            // forge-lint: disable-next-line(unsafe-typecast)
            return $.epochs[uint40(requestId)].depositRequest[controller];
        }
    }

    ////////////////////////////////
    // ## EIP7540 Deposit Flow ## //
    ////////////////////////////////

    /// @dev Unusable when paused. Modifier not needed as it's overridden.
    /// @notice Request deposit of assets into the vault.
    /// @param assets The amount of assets to deposit.
    /// @param controller The controller is the address that will manage the request.
    /// @param owner The owner of the assets.
    function _requestDeposit(
        uint256 assets,
        address controller,
        address owner,
        address referral
    ) public returns (uint256) {
        if (!AccessableLib.isAllowed(owner)) revert AddressNotAllowed(owner);
        if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
        if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);

        registerSubAccount(controller);
        uint256 claimable = claimableDepositRequest(0, controller);
        if (claimable > 0) {
            // only the controller's own request claims for it, so nobody else decides when or where it is paid
            if (controller != msg.sender) revert ManualClaimRequired(controller);
            _deposit(claimable, controller, controller);
        }

        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        // after the auto-claim above, so a claimable request is not orphaned by the standby id
        bool standby = $.depositCherryPick;
        uint40 _depositId = standby ? STANDBY_DEPOSIT_ID : $.depositEpochId;
        if ($.lastDepositRequestId[controller] != _depositId) {
            if (pendingDepositRequest(0, controller) > 0) {
                revert OnlyOneRequestAllowed();
            }
            $.lastDepositRequestId[controller] = _depositId;
        }
        // last request is standby: it can be increased until a valuation proposal freezes it
        else if (standby && _isStandbyDepositFrozen(controller)) {
            revert OnlyOneRequestAllowed();
        }

        if (msg.value != 0) {
            // if user sends eth and the underlying is wETH we will wrap it for him
            if (asset() == address($.wrappedNativeToken)) {
                // enforce maxCap against the actual amount of native assets being deposited
                _onlyUnderMaxCap(msg.value);
                $.pendingSilo.depositEth{value: msg.value}();
                assets = msg.value;
            } else {
                revert CantDepositNativeToken();
            }
        } else {
            _onlyUnderMaxCap(assets);
            IERC20(asset()).safeTransferFrom(owner, address($.pendingSilo), assets);
        }
        $.epochs[_depositId].depositRequest[controller] += assets;
        if ($.epochs[_depositId].depositRequest[controller] < $.minDeposit) revert BelowMinDeposit();
        if (standby) {
            $.standbyAssets += assets;
            // records the epoch of this request: the next proposal moves depositEpochId past it and freezes it
            uint40 epochId = $.depositEpochId;
            $.standbyDepositEpochId[controller] = epochId;
            emit StandbyDepositRequest(controller, epochId, assets, $.standbyAssets);
        }

        emit IERC7540Deposit.DepositRequest(controller, owner, _depositId, msg.sender, assets);
        if (referral != address(0)) {
            emit Referral(referral, owner, _depositId, assets);
        }
        return _depositId;
    }

    /// @notice Claim the assets from the vault after a request has been settled.
    /// @param assets The assets to deposit.
    /// @param receiver The receiver of the shares.
    /// @param controller The controller, who owns the deposit request.
    /// @return shares The corresponding shares.
    function _deposit(
        uint256 assets,
        address receiver,
        address controller
    ) public returns (uint256 shares) {
        // when the super operator initiates the deposit call, we don't check the whitelist
        if (!RolesLib.isSuperOperator(controller, msg.sender)) {
            if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
            if (!AccessableLib.isAllowed(receiver)) revert AddressNotAllowed(receiver);
            if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
            if (AccessableLib.isTransferDisabled() && _payee(controller) != _payee(receiver)) {
                revert TransfersDisabled();
            }
        }
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        uint40 requestId = $.lastDepositRequestId[controller];
        if (!_isDepositClaimable(requestId)) {
            revert RequestIdNotClaimable();
        }

        $.epochs[requestId].depositRequest[controller] -= assets;
        uint256 grossShares = ERC7540(address(this)).convertToShares(assets, requestId);

        // introduced in v0.6.0
        // we need to take into account the entry fee to compute the shares
        uint256 entryFeeShares = FeeLib.computeFee(grossShares, getSettlementEntryFeeRate(requestId));
        shares = grossShares - entryFeeShares;

        IERC20(address(this)).safeTransfer(receiver, shares);

        emit IERC4626.Deposit(controller, receiver, assets, shares);
    }

    /// @notice Mint shares from the vault.
    /// @param shares The shares to mint after fees.
    /// @param receiver The receiver of the shares.
    /// @param controller The controller, who owns the mint request.
    /// @return assets The corresponding assets.
    function _mint(
        uint256 shares,
        address receiver,
        address controller
    ) public returns (uint256 assets) {
        // when the super operator initiates the mint call, we don't check the whitelist
        if (!RolesLib.isSuperOperator(controller, msg.sender)) {
            if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
            if (!AccessableLib.isAllowed(receiver)) revert AddressNotAllowed(receiver);
            if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
            if (AccessableLib.isTransferDisabled() && _payee(controller) != _payee(receiver)) {
                revert TransfersDisabled();
            }
        }
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        uint40 requestId = $.lastDepositRequestId[controller];
        if (!_isDepositClaimable(requestId)) {
            revert RequestIdNotClaimable();
        }

        // introduced in v0.6.0
        // we need to take into account the entry fee to compute the assets
        uint256 grossShares = shares + FeeLib.computeFeeReverse(shares, getSettlementEntryFeeRate(requestId));
        assets = convertToAssets(grossShares, requestId, Math.Rounding.Ceil);
        $.epochs[requestId].depositRequest[controller] -= assets;

        IERC20(address(this)).safeTransfer(receiver, shares);

        emit IERC4626.Deposit(controller, receiver, assets, shares);
    }

    /// @notice Cancels a pending deposit request and returns assets to the controller, or to its owner
    /// @dev A request frozen by a valuation proposal is cancelable again once none is pending. Unusable when paused.
    /// @param controller The controller whose deposit request should be canceled
    function cancelRequestDeposit(
        address controller
    ) public {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        if (!AccessableLib.isAllowed(controller)) {
            revert AddressNotAllowed(controller);
        }

        uint40 requestId = $.lastDepositRequestId[controller];
        uint256 requestedAmount = $.epochs[requestId].depositRequest[controller];
        if (_isDepositClaimable(requestId)) revert RequestNotCancelable(requestId);

        bool proposalPending = $.newTotalAssets != type(uint256).max || $.isTotalAssetsProposedWithReference;
        if (requestId == STANDBY_DEPOSIT_ID) {
            if (proposalPending && _isStandbyDepositFrozen(controller) && !_isSuperOperator(controller, msg.sender)) {
                revert RequestNotCancelable(requestId);
            }
            $.standbyAssets -= requestedAmount;
        } else if (requestId != $.depositEpochId) {
            if (proposalPending && !_isSuperOperator(controller, msg.sender)) revert RequestNotCancelable(requestId);
            // frozen classic request: the batch waiting to be settled must not keep assets that left the silo
            $.settles[$.depositSettleId].pendingAssets -= requestedAmount;
        }

        address receiver = _allowedPayee(controller);
        $.epochs[requestId].depositRequest[controller] = 0;
        IERC20(asset()).safeTransferFrom(address($.pendingSilo), receiver, requestedAmount);

        emit DepositRequestCanceled(requestId, controller);
    }

    /// @notice Cancels a pending redeem request and returns shares to the controller, or to its owner
    /// @dev Can only be called in the same epoch as the request. Unusable when paused.
    /// @param controller The controller whose redeem request should be canceled
    function cancelRequestRedeem(
        address controller
    ) public {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        uint40 requestId = $.lastRedeemRequestId[controller];
        uint256 requestedAmount = $.epochs[requestId].redeemRequest[controller];
        // classic request: cancelable until the next valuation proposal freezes it
        if (requestId != STANDBY_REDEEM_ID) {
            if (requestId != $.redeemEpochId) {
                // frozen classic request: only the super operator can cancel it, until it is settled
                if (_isRedeemClaimable(requestId) || !_isSuperOperator(controller, msg.sender)) {
                    revert RequestNotCancelable(requestId);
                }
                // the batch waiting to be settled must not keep shares that left the silo
                $.settles[$.redeemSettleId].pendingShares -= requestedAmount;
            }
        }
        // standby request settled by close
        else if (_isRedeemClaimable(requestId)) {
            revert RequestNotCancelable(requestId);
        }
        // frozen standby request: only the super operator can cancel it
        else if (_isStandbyRedeemFrozen(controller) && !_isSuperOperator(controller, msg.sender)) {
            revert RequestNotCancelable(requestId);
        } else {
            $.standbyShares -= requestedAmount;
        }

        $.epochs[requestId].redeemRequest[controller] = 0;
        ERC7540(address(this)).transmitFrom(address($.pendingSilo), _payee(controller), requestedAmount);

        emit RedeemRequestCanceled(requestId, controller, requestedAmount);
    }

    ///////////////////////////////
    // ## EIP7540 Redeem Flow ## //
    ///////////////////////////////

    /// @notice Redeem shares from the vault.
    /// @param shares The shares to redeem.
    /// @param receiver The receiver of the assets.
    /// @param controller The controller, who owns the redeem request.
    /// @return assets The corresponding assets.
    function _redeem(
        uint256 shares,
        address receiver,
        address controller
    ) public returns (uint256 assets) {
        // when the super operator initiates the redeem call, we don't check the whitelist
        if (!RolesLib.isSuperOperator(controller, msg.sender)) {
            if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
            if (!AccessableLib.isAllowed(receiver)) revert AddressNotAllowed(receiver);
            if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
        }
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        uint40 requestId = $.lastRedeemRequestId[controller];
        if (!_isRedeemClaimable(requestId)) {
            revert RequestIdNotClaimable();
        }

        $.epochs[requestId].redeemRequest[controller] -= shares;
        // introduced in v0.6.0
        uint256 exitFeeShares = FeeLib.computeFee(shares, getSettlementExitFeeRate(requestId));
        assets = convertToAssets(shares - exitFeeShares, requestId, Math.Rounding.Floor);
        // some assets revert on zero transfers, which would make a dust request unclaimable forever
        if (assets != 0) IERC20(asset()).safeTransfer(receiver, assets);

        emit IERC4626.Withdraw(msg.sender, receiver, controller, assets, shares);
    }

    /// @notice Withdraw assets from the vault.
    /// @param assets The assets to withdraw.
    /// @param receiver The receiver of the assets.
    /// @param controller The controller, who owns the request.
    /// @return shares The corresponding shares.
    function _withdraw(
        uint256 assets,
        address receiver,
        address controller
    ) public returns (uint256 shares) {
        // when the super operator initiates the redeem call, we don't check the whitelist
        if (!RolesLib.isSuperOperator(controller, msg.sender)) {
            if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
            if (!AccessableLib.isAllowed(receiver)) revert AddressNotAllowed(receiver);
            if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
        }
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();

        uint40 requestId = $.lastRedeemRequestId[controller];
        if (!_isRedeemClaimable(requestId)) {
            revert RequestIdNotClaimable();
        }

        shares = convertToShares(assets, requestId, Math.Rounding.Ceil);
        // introduced in v0.6.0
        // we need to take into account the exit fee to compute the shares
        shares += FeeLib.computeFeeReverse(shares, getSettlementExitFeeRate(requestId));
        $.epochs[requestId].redeemRequest[controller] -= shares;

        IERC20(asset()).safeTransfer(receiver, assets);

        emit IERC4626.Withdraw(msg.sender, receiver, controller, assets, shares);
    }

    /// @notice Records a standby request for a controller and returns STANDBY_REDEEM_ID. The caller adds the shares.
    /// @param controller The controller of the request.
    /// @param shares The shares added to the standby request.
    /// @return The standby request id.
    function requestStandbyRedeem(
        address controller,
        uint256 shares
    ) public returns (uint40) {
        _onlyOperatorOrSuperOperator(controller);
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        // last request is regular, or none: refuse while it is still pending (one request per controller); a
        // claimable one was already claimed by the caller, so the controller moves to the standby pool
        if ($.lastRedeemRequestId[controller] != STANDBY_REDEEM_ID) {
            if (pendingRedeemRequest(0, controller) > 0) revert OnlyOneRequestAllowed();
            $.lastRedeemRequestId[controller] = STANDBY_REDEEM_ID;
        }
        // last request is standby: it can be increased until a valuation proposal freezes it
        else if (_isStandbyRedeemFrozen(controller)) {
            revert OnlyOneRequestAllowed();
        }
        $.standbyShares += shares;
        // records the epoch of this request: the next proposal moves redeemEpochId past it and freezes it
        uint40 epochId = $.redeemEpochId;
        $.standbyRedeemEpochId[controller] = epochId;
        emit StandbyRedeemRequest(controller, epochId, shares, $.standbyShares);
        return STANDBY_REDEEM_ID;
    }

    /// @notice Returns true if the controller holds a standby deposit request made before the last valuation proposal.
    /// @param controller The controller.
    /// @return True if the standby deposit request is frozen.
    function _isStandbyDepositFrozen(
        address controller
    ) internal view returns (bool) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        return $.epochs[STANDBY_DEPOSIT_ID].depositRequest[controller] != 0
            && $.standbyDepositEpochId[controller] != $.depositEpochId;
    }

    /// @dev Returns true if a deposit request id is claimable: settled, or the standby pool settled by close.
    /// @param requestId The request id.
    /// @return True if the request id is claimable.
    function _isDepositClaimable(
        uint256 requestId
    ) internal view returns (bool) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (requestId != STANDBY_DEPOSIT_ID) return requestId <= $.lastDepositEpochIdSettled;
        // the standby pool is only settled by close
        else if (VaultLib._getVaultStorage().state != State.Closed) return false;
        // close skips a batch with no pending assets, leaving the standby settle id without settle data
        else return $.epochs[STANDBY_DEPOSIT_ID].settleId < $.depositSettleId;
    }

    /// @notice Returns true if the controller holds a standby redeem request made before the last valuation proposal.
    /// @param controller The controller.
    /// @return True if the standby redeem request is frozen.
    function _isStandbyRedeemFrozen(
        address controller
    ) internal view returns (bool) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        return $.epochs[STANDBY_REDEEM_ID].redeemRequest[controller] != 0
            && $.standbyRedeemEpochId[controller] != $.redeemEpochId;
    }

    /// @dev Returns true if a redeem request id is claimable: settled, or the standby pool settled by close.
    /// @param requestId The request id.
    /// @return True if the request id is claimable.
    function _isRedeemClaimable(
        uint256 requestId
    ) internal view returns (bool) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        if (requestId != STANDBY_REDEEM_ID) return requestId <= $.lastRedeemEpochIdSettled;
        // the standby pool is only settled by close
        else if (VaultLib._getVaultStorage().state != State.Closed) return false;
        // close skips a batch with no pending shares, leaving the standby settle id without settle data
        else return $.epochs[STANDBY_REDEEM_ID].settleId < $.redeemSettleId;
    }

    ////////////////////////////////
    // ## SETTLEMENT FUNCTIONS ## //
    ////////////////////////////////

    /// @notice Applies the new valuation, takes fees and settles the requests selected by `mode` and the picks.
    /// @dev Called by the safe through the vault. Picks are atomic: they revert unless their batch settles.
    /// @param _newTotalAssets The proposed total assets to apply.
    /// @param mode The requests to settle.
    /// @param depositPicks Standby deposit requests to settle, in strictly ascending controller order.
    /// @param redeemPicks Standby redeem requests to settle, in strictly ascending controller order.
    function settle(
        uint256 _newTotalAssets,
        SettleMode mode,
        DepositPick[] calldata depositPicks,
        RedeemPick[] calldata redeemPicks
    ) public {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        uint256 _previousTotalAssets = $.totalAssets;
        updateTotalAssets(_newTotalAssets);
        // only labels FeeTaken; nothing reads it for management and performance fees, so it could be 0 instead
        uint40 contextId =
            mode == SettleMode.Redeem ? $.redeemSettleId : mode == SettleMode.None ? 0 : $.depositSettleId;
        FeeLib.takeManagementAndPerformanceFees(contextId, _previousTotalAssets);

        if (mode == SettleMode.Deposit || mode == SettleMode.Both) {
            (bool[] memory depositPartials, uint40 depositEpochId) = _applyDepositPicks(depositPicks);
            settleDeposit(msg.sender);
            for (uint256 i; i < depositPicks.length; i++) {
                if (depositPartials[i]) {
                    _payPartialDepositPick(depositPicks[i].controller, depositPicks[i].assets, depositEpochId);
                }
            }
        } else if (depositPicks.length != 0) {
            revert PicksNotAllowed();
        }
        if (mode == SettleMode.Redeem || mode == SettleMode.Both) {
            (bool[] memory redeemPartials, uint40 redeemEpochId) = _applyRedeemPicks(redeemPicks);
            settleRedeem(msg.sender);
            address _asset = asset();
            for (uint256 i; i < redeemPicks.length; i++) {
                if (redeemPartials[i]) {
                    _payPartialRedeemPick(_asset, redeemPicks[i].controller, redeemPicks[i].shares, redeemEpochId);
                }
            }
        } else if (redeemPicks.length != 0) {
            revert PicksNotAllowed();
        }
    }

    /// @dev Moves picked standby shares into the redeem batch of the frozen epoch. Returns which picks are partial.
    /// @param picks The picks, in strictly ascending controller order.
    /// @return partials Whether each pick leaves a standby remainder.
    /// @return epochId The frozen redeem epoch the picks join.
    function _applyRedeemPicks(
        RedeemPick[] calldata picks
    ) internal returns (bool[] memory partials, uint40 epochId) {
        partials = new bool[](picks.length);
        if (picks.length == 0) return (partials, 0);

        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        // picked requests move to the frozen epoch waiting to be settled; if there is none, nothing can be picked.
        // should be unreachable: a frozen request implies a pending proposal, which froze an epoch
        if ($.redeemEpochId <= $.lastRedeemEpochIdSettled + 2) revert NoFrozenEpoch();
        epochId = $.redeemEpochId - 2;

        address previous;
        uint256 picked;
        for (uint256 i; i < picks.length; i++) {
            address controller = picks[i].controller;
            uint256 shares = picks[i].shares;
            if (controller <= previous) revert PicksNotSorted();
            previous = controller;
            if (shares == 0) revert ZeroPick(controller);
            if (!_isStandbyRedeemFrozen(controller)) revert PickNotFrozen(controller);

            uint256 standby = $.epochs[STANDBY_REDEEM_ID].redeemRequest[controller];
            if (shares > standby) revert PickExceedsStandby(controller, shares, standby);
            $.epochs[STANDBY_REDEEM_ID].redeemRequest[controller] = standby - shares;
            if (standby == shares) {
                $.epochs[epochId].redeemRequest[controller] += shares;
                $.lastRedeemRequestId[controller] = epochId;
            } else {
                // decided here, not re-read from storage when paying, so a reentrant request cannot change it
                partials[i] = true;
            }
            picked += shares;
            emit RedeemRequestPicked(controller, epochId, shares, standby - shares);
        }
        $.settles[$.redeemSettleId].pendingShares += picked;
        uint256 standbyShares = $.standbyShares - picked;
        $.standbyShares = standbyShares;
        emit StandbySharesPicked(epochId, picked, standbyShares);
    }

    /// @dev Pays a partial redeem pick its assets at the price and exit fee rate of the settlement of `epochId`.
    /// @param _asset The vault's underlying asset.
    /// @param controller The controller, whose payee receives the assets.
    /// @param shares The picked shares.
    /// @param epochId The settled epoch.
    function _payPartialRedeemPick(
        address _asset,
        address controller,
        uint256 shares,
        uint40 epochId
    ) internal {
        if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
        address receiver = _allowedPayee(controller);
        uint256 exitFeeShares = FeeLib.computeFee(shares, getSettlementExitFeeRate(epochId));
        uint256 assets = convertToAssets(shares - exitFeeShares, epochId, Math.Rounding.Floor);
        // some assets revert on zero transfers, which would revert the whole settlement
        if (assets != 0) IERC20(_asset).safeTransfer(receiver, assets);
        emit IERC4626.Withdraw(msg.sender, receiver, controller, assets, shares);
    }

    /// @dev Moves picked standby assets into the deposit batch of the frozen epoch. Returns which picks are partial.
    /// @param picks The picks, in strictly ascending controller order.
    /// @return partials Whether each pick leaves a standby remainder.
    /// @return epochId The frozen deposit epoch the picks join.
    function _applyDepositPicks(
        DepositPick[] calldata picks
    ) internal returns (bool[] memory partials, uint40 epochId) {
        partials = new bool[](picks.length);
        if (picks.length == 0) return (partials, 0);

        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        // picked requests move to the frozen epoch waiting to be settled; if there is none, nothing can be picked.
        // should be unreachable: a frozen request implies a pending proposal, which froze an epoch
        if ($.depositEpochId <= $.lastDepositEpochIdSettled + 2) revert NoFrozenEpoch();
        epochId = $.depositEpochId - 2;

        address previous;
        uint256 picked;
        for (uint256 i; i < picks.length; i++) {
            address controller = picks[i].controller;
            uint256 assets = picks[i].assets;
            if (controller <= previous) revert PicksNotSorted();
            previous = controller;
            if (assets == 0) revert ZeroPick(controller);
            if (!_isStandbyDepositFrozen(controller)) revert PickNotFrozen(controller);

            uint256 standby = $.epochs[STANDBY_DEPOSIT_ID].depositRequest[controller];
            if (assets > standby) revert PickExceedsStandby(controller, assets, standby);
            $.epochs[STANDBY_DEPOSIT_ID].depositRequest[controller] = standby - assets;
            if (standby == assets) {
                $.epochs[epochId].depositRequest[controller] += assets;
                $.lastDepositRequestId[controller] = epochId;
            } else {
                // decided here, not re-read from storage when paying, so a reentrant request cannot change it
                partials[i] = true;
            }
            picked += assets;
            emit DepositRequestPicked(controller, epochId, assets, standby - assets);
        }
        $.settles[$.depositSettleId].pendingAssets += picked;
        uint256 standbyAssets = $.standbyAssets - picked;
        $.standbyAssets = standbyAssets;
        emit StandbyAssetsPicked(epochId, picked, standbyAssets);
    }

    /// @dev Pays a partial deposit pick its shares at the price and entry fee rate of the settlement of `epochId`.
    /// @param controller The controller, whose payee receives the shares.
    /// @param assets The picked assets.
    /// @param epochId The settled epoch.
    function _payPartialDepositPick(
        address controller,
        uint256 assets,
        uint40 epochId
    ) internal {
        if (!AccessableLib.isAllowed(controller)) revert AddressNotAllowed(controller);
        address receiver = _allowedPayee(controller);
        uint256 shares = convertToShares(assets, epochId, Math.Rounding.Floor);
        shares -= FeeLib.computeFee(shares, getSettlementEntryFeeRate(epochId));
        IERC20(address(this)).safeTransfer(receiver, shares);
        emit IERC4626.Deposit(controller, receiver, assets, shares);
    }

    /// @notice Settles pending deposit requests by minting shares and transferring assets to the custodian
    /// @dev Computes entry fees and distributes them. Updates epoch and settlement tracking state.
    /// @param assetsCustodian The address that will receive the deposited assets (typically the safe)
    /// @return sharesToMint The total amount of shares minted during settlement
    function settleDeposit(
        address assetsCustodian
    ) public returns (uint256 sharesToMint) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        uint40 depositSettleId = $.depositSettleId;

        uint256 _pendingAssets = $.settles[depositSettleId].pendingAssets;
        if (_pendingAssets == 0) return 0;

        uint256 shares = IERC4626(address(this)).convertToShares(_pendingAssets);

        // cache
        uint256 _totalAssets = IERC4626(address(this)).totalAssets();
        uint256 _totalSupply = IERC4626(address(this)).totalSupply();
        uint40 lastDepositEpochIdSettled = $.depositEpochId - 2;

        SettleData storage settleData = $.settles[depositSettleId];
        uint16 _entryFeeRate = FeeLib.feeRates().entryRate;

        settleData.totalAssets = _totalAssets;
        settleData.totalSupply = _totalSupply;
        // added in v0.6.0
        // this will be used when a user claims his deposit request
        settleData.entryFeeRate = _entryFeeRate;

        _totalAssets += _pendingAssets;
        _totalSupply += shares;

        // introduced in v0.6.0
        uint256 entryFeeShares = FeeLib.computeFee(shares, _entryFeeRate);
        ERC7540(address(this)).forge(address(this), shares - entryFeeShares);
        FeeLib.takeFees(entryFeeShares, FeeType.Entry, _entryFeeRate, depositSettleId);

        $.totalAssets = _totalAssets;
        $.depositSettleId = depositSettleId + 2;
        $.lastDepositEpochIdSettled = lastDepositEpochIdSettled;

        IERC20(asset()).safeTransferFrom(address($.pendingSilo), assetsCustodian, _pendingAssets);

        emit SettleDeposit(
            lastDepositEpochIdSettled, depositSettleId, _totalAssets, _totalSupply, _pendingAssets, shares
        );
    }

    /// @dev This function will redeem the pending shares of the pendingSilo.
    /// and save the redeem parameters in the settleData.
    /// @param assetsCustodian The address that holds the assets.
    /// @return assetsToWithdraw The assets taken from the custodian.
    function settleRedeem(
        address assetsCustodian
    ) public returns (uint256 assetsToWithdraw) {
        ERC7540.ERC7540Storage storage $ = _getERC7540Storage();
        uint40 redeemSettleId = $.redeemSettleId;

        address _asset = asset();
        uint16 _exitFeeRate = FeeLib.feeRates().exitRate;

        // amount of shares that are pending to be redeemed
        uint256 pendingShares = $.settles[redeemSettleId].pendingShares;

        // out of this amount of shares, we compute the exit fees
        uint256 exitFeeShares = FeeLib.computeFee(pendingShares, _exitFeeRate);

        // the actual amount of assets that will be withdrawn
        assetsToWithdraw = IERC4626(address(this)).convertToAssets(pendingShares - exitFeeShares);
        // settle even a batch worth 0 assets, otherwise its requests stay stuck (epoch closed, not cancelable)
        if (pendingShares == 0) return 0;
        // read after settleDeposit, which may have funded the safe
        if (assetsToWithdraw > IERC20(_asset).balanceOf(assetsCustodian)) revert InsufficientSafeAssets();

        // cache
        uint256 _totalAssets = IERC4626(address(this)).totalAssets();
        uint256 _totalSupply = IERC4626(address(this)).totalSupply();
        uint40 lastRedeemEpochIdSettled = $.redeemEpochId - 2;

        SettleData storage settleData = $.settles[redeemSettleId];

        settleData.totalAssets = _totalAssets;
        settleData.totalSupply = _totalSupply;

        // added in v0.6.0
        // this will be used when a user claims his redeem request
        settleData.exitFeeRate = _exitFeeRate;

        // external call
        // we burn the pending shares via a library function
        ERC7540(address(this)).void(address($.pendingSilo), pendingShares);

        // we mint back shares as the exit fees
        FeeLib.takeFees(exitFeeShares, FeeType.Exit, _exitFeeRate, redeemSettleId);

        _totalAssets -= assetsToWithdraw;
        _totalSupply -= (pendingShares - exitFeeShares);

        $.totalAssets = _totalAssets;

        $.redeemSettleId = redeemSettleId + 2;
        $.lastRedeemEpochIdSettled = lastRedeemEpochIdSettled;

        if (assetsToWithdraw != 0) IERC20(_asset).safeTransferFrom(assetsCustodian, address(this), assetsToWithdraw);

        emit SettleRedeem(
            lastRedeemEpochIdSettled, redeemSettleId, _totalAssets, _totalSupply, assetsToWithdraw, pendingShares
        );
    }

    // Introduced with v0.6.0
    /// @notice Returns the exit fee rate for the settlement matching the given epoch ID.
    /// @param epochId The epoch ID.
    /// @return exitFeeRate The exit fee rate.
    function getSettlementExitFeeRate(
        uint40 epochId
    ) public view returns (uint16) {
        uint40 settleId = _getERC7540Storage().epochs[epochId].settleId;
        return _getERC7540Storage().settles[settleId].exitFeeRate;
    }

    /// @notice Returns the entry fee rate for the settlement matching the given epoch ID.
    /// @param epochId The epoch ID.
    /// @return entryFeeRate The entry fee rate.
    function getSettlementEntryFeeRate(
        uint40 epochId
    ) public view returns (uint16) {
        uint40 settleId = _getERC7540Storage().epochs[epochId].settleId;
        return _getERC7540Storage().settles[settleId].entryFeeRate;
    }

    /// @notice Checks if synchronous redeem is currently allowed
    /// @return True if the sync mode permits sync redeems and total assets has not expired
    function isSyncRedeemAllowed() public view returns (bool) {
        SyncMode mode = _getERC7540Storage().syncMode;
        return (mode == SyncMode.SyncRedeem || mode == SyncMode.Both) && isTotalAssetsValid();
    }

    /// @notice Checks if synchronous deposit is currently allowed
    /// @return True if the sync mode permits sync deposits and total assets has not expired
    function isSyncDepositAllowed() public view returns (bool) {
        SyncMode mode = _getERC7540Storage().syncMode;
        return (mode == SyncMode.SyncDeposit || mode == SyncMode.Both) && isTotalAssetsValid();
    }

    /// @notice Checks if the total assets valuation is still valid (not expired)
    /// @return True if the current timestamp is before the total assets expiration
    function isTotalAssetsValid() public view returns (bool) {
        return block.timestamp < _getERC7540Storage().totalAssetsExpiration;
    }

    /// @notice Checks if the contract supports the given interface
    /// @param interfaceId The interface identifier to check
    /// @return True if the interface is supported
    function supportsInterface(
        bytes4 interfaceId
    ) public pure returns (bool) {
        return interfaceId == 0x2f0a18c5 // IERC7575
            || interfaceId == 0xf815c03d // IERC7575 shares
            || interfaceId == 0xce3bbe50 // IERC7540Deposit
            || interfaceId == 0x620ee8e4 // IERC7540Redeem
            || interfaceId == 0xe3bc4e65 // IERC7540
            || interfaceId == type(IERC165).interfaceId;
    }

    /// @dev Returns the underlying asset address of the vault
    /// @return The address of the underlying ERC20 asset
    function asset() internal view returns (address) {
        return IERC4626(address(this)).asset();
    }
}
