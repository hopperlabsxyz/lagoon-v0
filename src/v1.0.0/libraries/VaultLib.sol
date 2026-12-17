// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {ERC7540} from "../ERC7540.sol";
import {FeeLib} from "../libraries/FeeLib.sol";
import {FeeType, State, SyncMode} from "../primitives/Enums.sol";
import {
    AddressNotAllowed,
    BelowMinDeposit,
    BelowMinimumAssets,
    CantDepositNativeToken,
    Closed,
    InvalidReceiver,
    NotClosing,
    NotOpen,
    SyncOperationNotAllowed,
    TotalAssetsExpired
} from "../primitives/Errors.sol";
import {
    DepositSync,
    HaircutTaken,
    Referral,
    StateUpdated,
    SyncRedeemTotalAssets,
    WithdrawSync
} from "../primitives/Events.sol";
import {VaultStorage} from "../primitives/VaultStorage.sol";
import {AccessableLib} from "./AccessableLib.sol";
import {ERC7540Lib} from "./ERC7540Lib.sol";
import {RolesLib} from "./RolesLib.sol";
import {UnwindLib} from "./UnwindLib.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

library VaultLib {
    using SafeERC20 for IERC20;
    using Math for uint256;

    // keccak256(abi.encode(uint256(keccak256("hopper.storage.vault")) - 1)) & ~bytes32(uint256(0xff))
    /// @custom:storage-location erc7201:hopper.storage.vault
    // solhint-disable-next-line const-name-snakecase
    bytes32 private constant vaultStorage = 0x0e6b3200a60a991c539f47dddaca04a18eb4bcf2b53906fb44751d827f001400;

    /// @notice Returns the storage struct of the vault.
    /// @return _vaultStorage The storage struct of the vault.
    function _getVaultStorage() internal pure returns (VaultStorage storage _vaultStorage) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            _vaultStorage.slot := vaultStorage
        }
    }

    /// @dev Reverts if the vault is not in the Open state
    function _onlyOpen() internal view {
        State _state = _getVaultStorage().state;
        if (_state != State.Open) revert NotOpen(_state);
    }

    /// @dev Reverts if the vault is not in the Closing state
    function _onlyClosing() internal view {
        State _state = _getVaultStorage().state;
        if (_state != State.Closing) revert NotClosing(_state);
    }

    /// @dev Reverts if the vault is in the Closed state
    function _onlyNotClosed() internal view {
        State _state = _getVaultStorage().state;
        if (_state == State.Closed) revert Closed();
    }

    /// @dev Reverts if synchronous deposits are not allowed by the current sync mode or if total assets is expired
    function _syncDepositAllowed() internal view {
        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        SyncMode mode = $.syncMode;
        if (mode != SyncMode.SyncDeposit && mode != SyncMode.Both) {
            revert SyncOperationNotAllowed();
        }
        if (!ERC7540Lib.isTotalAssetsValid()) {
            revert TotalAssetsExpired();
        }
    }

    /// @dev Reverts if synchronous redeems are not allowed by the current sync mode or if total assets is expired
    function _syncRedeemAllowed() internal view {
        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        SyncMode mode = $.syncMode;
        if (mode != SyncMode.SyncRedeem && mode != SyncMode.Both) {
            revert SyncOperationNotAllowed();
        }
        if (!ERC7540Lib.isTotalAssetsValid()) {
            revert TotalAssetsExpired();
        }
    }

    /// @notice Turns off both cherry-pick modes, proposes the pending valuation again and moves the vault to Closing.
    /// @dev Proposing again freezes the requests made since the last proposal, so `close` settles them. At most one
    /// of the total assets value and the referenced proposal is pending.
    function initiateClosing() public {
        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        if ($.redeemCherryPick) ERC7540Lib.setRedeemCherryPickMode(false);
        if ($.depositCherryPick) ERC7540Lib.setDepositCherryPickMode(false);
        if ($.newTotalAssets != type(uint256).max) {
            ERC7540Lib.updateNewTotalAssets($.newTotalAssets);
        }
        if ($.isTotalAssetsProposedWithReference) {
            ERC7540Lib.proposeTotalAssetsWithReference(
                $.referenceTotalAssets, $.proposedTotalAssetsWithReference, block.timestamp
            );
        }
        _getVaultStorage().state = State.Closing;
        emit StateUpdated(State.Closing);
    }

    /// @notice Closes the vault permanently, settling all pending requests and transferring assets
    /// @dev Takes management/performance fees, settles all deposits and redeems, then transfers total assets from the
    /// safe @param _newTotalAssets The final total assets value for the vault
    function close(
        uint256 _newTotalAssets
    ) public {
        uint256 _previousTotalAssets = ERC7540Lib._getERC7540Storage().totalAssets;
        ERC7540Lib.updateTotalAssets(_newTotalAssets);
        uint40 contextId = ERC7540Lib._getERC7540Storage().depositSettleId;
        FeeLib.takeManagementAndPerformanceFees(contextId, _previousTotalAssets);

        // the standby pools join the final batches in bulk, not through picks: a pick per request would let anyone
        // block the closing with enough standby requests to exceed the block gas limit
        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        uint40 depositSettleId = $.depositSettleId;
        $.settles[depositSettleId].pendingAssets += $.standbyAssets;
        $.standbyAssets = 0;
        // once close settles this batch, STANDBY_DEPOSIT_ID requests become claimable and need a settlement to be
        // priced against; no valuation proposal sets one for them, so it points to the batch settleDeposit writes below
        $.epochs[ERC7540Lib.STANDBY_DEPOSIT_ID].settleId = depositSettleId;
        ERC7540Lib.settleDeposit(msg.sender);

        uint40 redeemSettleId = $.redeemSettleId;
        $.settles[redeemSettleId].pendingShares += $.standbyShares;
        $.standbyShares = 0;
        // once close settles this batch, STANDBY_REDEEM_ID requests become claimable and need a settlement to be
        // priced against; no valuation proposal sets one for them, so it points to the batch settleRedeem writes below
        $.epochs[ERC7540Lib.STANDBY_REDEEM_ID].settleId = redeemSettleId;

        ERC7540Lib.settleRedeem(msg.sender);
        _getVaultStorage().state = State.Closed;

        // Transfer will fail if there are not enough assets inside the safe, making sure that redeem requests are
        // fulfilled
        uint256 _totalAssets = ERC7540Lib._getERC7540Storage().totalAssets;
        IERC20(IERC4626(address(this)).asset()).safeTransferFrom(msg.sender, address(this), _totalAssets);

        emit StateUpdated(State.Closed);
    }

    /// @notice Sync deposit body: moves the assets (or the native value, wrapped) to the safe, takes the entry fee and
    /// mints the shares. `value` is the caller's msg.value, unreadable from a library.
    function syncDeposit(
        uint256 assets,
        address receiver,
        address referral,
        uint256 value
    ) public returns (uint256 shares) {
        if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
        if (!AccessableLib.isAllowed(receiver)) revert AddressNotAllowed(receiver);

        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        address _safe = RolesLib._getRolesStorage().safe;

        if (value != 0) {
            // if user sends eth and the underlying is wETH we will wrap it for him
            if (ERC7540Lib.asset() == address($.wrappedNativeToken)) {
                // enforce maxCap against the actual amount of native assets being deposited
                ERC7540Lib._onlyUnderMaxCap(value);
                assets = value;
                // we do not send directly eth in case the safe is not payable
                $.pendingSilo.depositEth{value: assets}();
                IERC20(ERC7540Lib.asset()).safeTransferFrom(address($.pendingSilo), _safe, assets);
            } else {
                revert CantDepositNativeToken();
            }
        } else {
            ERC7540Lib._onlyUnderMaxCap(assets);
            IERC20(ERC7540Lib.asset()).safeTransferFrom(msg.sender, _safe, assets);
        }
        if (assets < $.minDeposit) revert BelowMinDeposit();
        shares = _liveConvertToShares(assets);
        uint16 entryRate = FeeLib.feeRates().entryRate;
        uint256 entryFeeShares = FeeLib.computeFee(shares, entryRate);
        shares -= entryFeeShares;
        FeeLib.takeFees(entryFeeShares, FeeType.Entry, entryRate, 0);

        $.totalAssets += assets;
        ERC7540(address(this)).forge(receiver, shares);

        emit DepositSync(msg.sender, receiver, assets, shares);

        emit Referral(referral, msg.sender, 0, assets);
    }

    /// @notice Sync redeem body: burns the shares, takes exit fee and haircut, and pays the assets from the liquidity
    /// account.
    function syncRedeem(
        uint256 shares,
        address receiver,
        uint256 minimumAssets
    ) public returns (uint256 assets) {
        if (!AccessableLib.isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
        if (!AccessableLib.isAllowed(receiver)) revert AddressNotAllowed(receiver);
        if (receiver == address(0)) revert InvalidReceiver(receiver);
        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();

        uint16 exitRate = FeeLib.feeRates().exitRate;
        // first we need to compute the exit fee
        uint256 exitFeeShares = FeeLib.computeFee(shares, exitRate);

        uint16 haircutRate = FeeLib.feeRates().haircutRate;
        uint256 haircutShares = FeeLib.computeFee(shares - exitFeeShares, haircutRate);

        // we act like the haircut did not happen for total assets subtraction
        // this allow us to maintain the same price per share, it will be naturally corrected at the next settlement
        uint256 assetsWithoutHaircut = _liveConvertToAssets(shares - exitFeeShares);

        assets = _liveConvertToAssets(shares - haircutShares - exitFeeShares);

        if (assets < minimumAssets) revert BelowMinimumAssets(assets, minimumAssets);

        // burn all the shares and remove the assets from the total assets
        ERC7540(address(this)).void(msg.sender, shares);
        $.totalAssets -= assetsWithoutHaircut;
        emit SyncRedeemTotalAssets(assetsWithoutHaircut);

        // take exit fees
        FeeLib.takeFees(exitFeeShares, FeeType.Exit, exitRate, 0);

        // transfer the assets to the receiver
        _payFromLiquidityAccount(receiver, assets);

        if (haircutShares > 0) {
            emit HaircutTaken(msg.sender, haircutShares, haircutRate);
        }

        emit WithdrawSync(msg.sender, receiver, msg.sender, assets, shares);
    }

    /// @dev Pays `assets` from the liquidity account (the safe by default), unwinding the liquidity buffer first if
    /// its idle assets are not enough.
    function _payFromLiquidityAccount(
        address receiver,
        uint256 assets
    ) internal {
        IERC20 _asset = IERC20(ERC7540Lib.asset());
        address account = UnwindLib.liquidityAccount();

        uint256 idle = _asset.balanceOf(account);
        if (idle < assets) UnwindLib.unwind(account, assets - idle);

        _asset.safeTransferFrom(account, receiver, assets);
    }

    /// @notice Shares obtained by depositing `assets` synchronously at the live price, net of entry fee; 0 if not
    /// allowed.
    function previewSyncDeposit(
        uint256 assets
    ) public view returns (uint256 shares) {
        if (Pausable(address(this)).paused() || !ERC7540Lib.isSyncDepositAllowed()) return 0;
        shares = _liveConvertToShares(assets);
        shares -= FeeLib.computeFee(shares, FeeLib.feeRates().entryRate);
    }

    /// @notice Assets obtained by redeeming `shares` synchronously at the live price, net of exit fee and haircut; 0 if
    /// not allowed.
    function previewSyncRedeem(
        uint256 shares
    ) public view returns (uint256 assets) {
        if (Pausable(address(this)).paused() || !ERC7540Lib.isSyncRedeemAllowed()) return 0;
        uint256 exitFeeShares = FeeLib.computeFee(shares, FeeLib.feeRates().exitRate);
        uint256 haircutShares = FeeLib.computeFee(shares - exitFeeShares, FeeLib.feeRates().haircutRate);
        assets = _liveConvertToAssets(shares - exitFeeShares - haircutShares);
    }

    /// @dev Same formula as ERC4626Upgradeable._convertToShares (floor) on the live totalAssets / totalSupply.
    function _liveConvertToShares(
        uint256 assets
    ) internal view returns (uint256) {
        return assets.mulDiv(
            IERC20(address(this)).totalSupply() + 10 ** ERC7540Lib.decimalsOffset(),
            ERC7540Lib._getERC7540Storage().totalAssets + 1,
            Math.Rounding.Floor
        );
    }

    /// @dev Same formula as ERC4626Upgradeable._convertToAssets (floor) on the live totalAssets / totalSupply.
    function _liveConvertToAssets(
        uint256 shares
    ) internal view returns (uint256) {
        return shares.mulDiv(
            ERC7540Lib._getERC7540Storage().totalAssets + 1,
            IERC20(address(this)).totalSupply() + 10 ** ERC7540Lib.decimalsOffset(),
            Math.Rounding.Floor
        );
    }
}
