// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {ERC7540} from "../ERC7540.sol";
import {ERC7540Lib} from "../libraries/ERC7540Lib.sol";
import {FeeLib} from "../libraries/FeeLib.sol";
import {RolesLib} from "../libraries/RolesLib.sol";
import {UnwindLib} from "../libraries/UnwindLib.sol";
import {VaultLib} from "../libraries/VaultLib.sol";
import {FeeType, SettleMode, SyncMode} from "../primitives/Enums.sol";
import {DepositPick, RedeemPick} from "../primitives/Struct.sol";
import {VaultStorage} from "../primitives/VaultStorage.sol";

import {VaultInit} from "./VaultInit.sol";

import {Accessable} from "../Accessable.sol";
import {FeeManager} from "../FeeManager.sol";
import {ERC20Lib} from "../libraries/ERC20Lib.sol";
import {AccessMode, State} from "../primitives/Enums.sol";
import {
    AddressNotAllowed,
    BelowMinimumAssets,
    CantDepositNativeToken,
    Closed,
    ERC7540InvalidOperator,
    GuardrailsViolation,
    InvalidReceiver,
    ManualClaimRequired,
    ValuationUpdateNotAllowed,
    VaultInitializationFailed
} from "../primitives/Errors.sol";

import {GuardrailsManager} from "../GuardRailsManager.sol";

import {
    DepositSync,
    HaircutTaken,
    MinDepositUpdated,
    Referral,
    TotalAssetsExpirationUpdated,
    WithdrawSync
} from "../primitives/Events.sol";
import {ERC4626Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC20/extensions/ERC4626Upgradeable.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

using SafeERC20 for IERC20;
using Math for uint256;

/// @notice Initialization parameters for the vault.
/// @param underlying The address of the underlying asset.
/// @param name The name of the vault and by extension the ERC20 token.
/// @param symbol The symbol of the vault and by extension the ERC20 token.
/// @param safe The address of the safe smart contract.
/// @param whitelistManager The address of the whitelist manager.
/// @param valuationManager The address of the valuation manager.
/// @param admin The address of the owner of the vault.
/// @param feeReceiver The address of the fee receiver.
/// @param managementRate The management fee rate.
/// @param performanceRate The performance fee rate.
/// @param accessMode The access mode (Whitelist or Blacklist).
/// @param entryRate The entry fee rate.
/// @param exitRate The exit fee rate.
/// @param haircutRate The haircut fee rate for synchronous redeems.
/// @param securityCouncil The address of the security council.
/// @param externalSanctionsList The address of the external sanctions list.
/// @param initialTotalAssets The initial total assets of the vault. It is used to ease vault migrations.
/// @param allowHighWaterMarkReset Whether the safe can reset the high water mark to current price per share.
struct InitStruct {
    IERC20 underlying;
    string name;
    string symbol;
    address safe;
    address whitelistManager;
    address valuationManager;
    address admin;
    address feeReceiver;
    uint16 managementRate;
    uint16 performanceRate;
    AccessMode accessMode;
    // added in v0.6.0
    uint16 entryRate;
    uint16 exitRate;
    uint16 haircutRate;
    address securityCouncil;
    address externalSanctionsList;
    uint256 initialTotalAssets;
    address superOperator;
    bool allowHighWaterMarkReset;
}

/// @custom:oz-upgrades-unsafe-allow delegatecall
/// @custom:oz-upgrades-unsafe-allow missing-initializer-call
/// @custom:oz-upgrades-from src/v0.5.1/Vault.sol:Vault
contract LagoonVault is ERC7540, Accessable, FeeManager, GuardrailsManager {
    /// @custom:oz-upgrades-unsafe-allow state-variable-immutable
    VaultInit immutable init;

    /// @custom:oz-upgrades-unsafe-allow constructor
    // solhint-disable-next-line ignoreConstructors
    constructor(
        bool disable
    ) {
        init = new VaultInit(disable);
        if (disable) _disableInitializers();
    }

    /// @notice Initializes the vault.
    /// @param data The encoded initialization parameters of the vault.
    function initialize(
        bytes memory data,
        address feeRegistry,
        address wrappedNativeToken
    ) public virtual {
        bytes memory callData =
            abi.encodeWithSignature("initialize(bytes,address,address)", data, feeRegistry, wrappedNativeToken);

        // Perform delegate call to the init contract
        (bool success,) = address(init).delegatecall(callData);

        // Revert if the delegate call failed
        if (!success) revert VaultInitializationFailed();
    }

    /////////////////////
    // ## MODIFIERS ## //
    /////////////////////

    /// @notice Reverts if the vault is not open.
    modifier onlyOpen() {
        VaultLib._onlyOpen();
        _;
    }

    /// @notice Reverts if the vault is not closing.
    modifier onlyClosing() {
        VaultLib._onlyClosing();
        _;
    }

    /// @notice Reverts if totalAssets is expired or sync deposit is not allowed.
    modifier syncDepositAllowed() {
        VaultLib._syncDepositAllowed();
        _;
    }

    /// @notice Reverts if totalAssets is expired or sync redeem is not allowed.
    modifier syncRedeemAllowed() {
        VaultLib._syncRedeemAllowed();
        _;
    }

    /////////////////////////////////////////////
    // ## DEPOSIT AND REDEEM FLOW FUNCTIONS ## //
    /////////////////////////////////////////////

    /// @notice Requests a deposit of assets into the vault (async flow, no referral).
    /// @param assets The amount of assets to deposit.
    /// @param controller The address of the controller involved in the deposit request.
    /// @param owner The address of the owner for whom the deposit is requested.
    /// @return requestId The epoch-based request identifier.
    function requestDeposit(
        uint256 assets,
        address controller,
        address owner
    ) public payable override onlyOperator(owner) whenNotPaused returns (uint256 requestId) {
        return _requestDeposit(assets, controller, owner, address(0));
    }

    /// @notice Requests a deposit of assets, subject to whitelist validation.
    /// @param assets The amount of assets to deposit.
    /// @param controller The address of the controller involved in the deposit request.
    /// @param owner The address of the owner for whom the deposit is requested.
    /// @param referral The address who referred the deposit.
    function requestDeposit(
        uint256 assets,
        address controller,
        address owner,
        address referral
    ) public payable onlyOperator(owner) whenNotPaused returns (uint256 requestId) {
        return _requestDeposit(assets, controller, owner, referral);
    }

    /// @notice Deposit in a synchronous fashion into the vault.
    /// @param assets The assets to deposit.
    /// @param receiver The receiver of the shares.
    /// @param referral The address who referred the deposit.
    /// @return shares The resulting shares.
    function syncDeposit(
        uint256 assets,
        address receiver,
        address referral
    ) public payable syncDepositAllowed onlyOpen returns (uint256 shares) {
        return VaultLib.syncDeposit(assets, receiver, referral, msg.value);
    }

    /// @notice Redeem in a synchronous fashion from the vault.
    /// @param shares The shares to redeem.
    /// @param receiver The receiver of the assets.
    /// @param minimumAssets The minimum amount of assets expected after fees.
    /// @return assets The resulting assets.
    function syncRedeem(
        uint256 shares,
        address receiver,
        uint256 minimumAssets
    ) public onlyOpen syncRedeemAllowed returns (uint256 assets) {
        return VaultLib.syncRedeem(shares, receiver, minimumAssets);
    }

    /// @notice Requests the redemption of tokens, subject to whitelist validation.
    /// @param shares The number of tokens to redeem.
    /// @param controller The address of the controller involved in the redemption request.
    /// @param owner The address of the token owner requesting redemption.
    /// @return requestId The id of the redeem request.
    function requestRedeem(
        uint256 shares,
        address controller,
        address owner
    ) public onlyOpen whenNotPaused returns (uint256 requestId) {
        return _requestRedeem(shares, controller, owner);
    }

    /// @notice Function to bundle a claim of shares and a request redeem. It can be convenient for UX.
    /// @dev if claimable == 0, it has the same behavior as requestRedeem function.
    /// @dev if claimable > 0, user shares follow this path: vault --> user ; user --> pendingSilo
    /// @param sharesToRedeem The number of shares to redeem.
    function claimSharesAndRequestRedeem(
        uint256 sharesToRedeem
    ) public onlyOpen whenNotPaused returns (uint40 requestId) {
        if (!isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);

        uint256 claimable = claimableDepositRequest(0, msg.sender);
        if (claimable > 0) _deposit(claimable, msg.sender, msg.sender);

        uint256 redeemId = _requestRedeem(sharesToRedeem, msg.sender, msg.sender);

        // casting to 'uint40' is safe because the epochId is always less than type(uint40).max
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint40(redeemId);
    }

    /// @dev Unusable when paused.
    /// @dev First _withdraw path: whenNotPaused via ERC20Pausable._update.
    /// @dev Second _withdraw path: whenNotPaused in ERC7540.
    /// @notice Withdraws assets from the vault, either from a settled redeem request or directly when closed.
    /// @param assets The amount of assets to withdraw.
    /// @param receiver The address receiving the assets.
    /// @param controller The controller who owns the redeem request or shares.
    /// @return The number of shares burned.
    function withdraw(
        uint256 assets,
        address receiver,
        address controller
    ) public override(ERC4626Upgradeable, IERC4626) whenNotPaused returns (uint256) {
        VaultStorage storage $ = VaultLib._getVaultStorage();

        if ($.state == State.Closed && claimableRedeemRequest(0, controller) == 0) {
            uint256 netShares = _convertToShares(assets, Math.Rounding.Ceil);
            uint16 exitRate = FeeLib.feeRates().exitRate;
            uint256 exitFeeShares = FeeLib.computeFeeReverse(netShares, exitRate);
            uint256 totalShares = netShares + exitFeeShares;
            FeeLib.takeFees(exitFeeShares, FeeType.Exit, exitRate, 0);
            _withdraw(msg.sender, receiver, controller, assets, totalShares); // sync
            return totalShares;
        } else {
            if (controller != msg.sender) {
                // msg.sender must be an operator or super operator
                if (!isOperatorOrSuperOperator(controller, msg.sender)) {
                    revert ERC7540InvalidOperator();
                }
                // operator must be whitelisted
                // if (!isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
            }
            return _withdraw(assets, receiver, controller); // async
        }
    }

    /// @dev Unusable when paused.
    /// @dev First _withdraw path: whenNotPaused via ERC20Pausable._update.
    /// @dev Second _withdraw path: whenNotPaused in ERC7540.
    /// @notice Claim assets from the vault. After a request is made and settled.
    /// @param shares The amount shares to convert into assets.
    /// @param receiver The receiver of the assets.
    /// @param controller The controller, who owns the redeem request.
    /// @return assets The corresponding assets.
    function redeem(
        uint256 shares,
        address receiver,
        address controller
    ) public override(ERC4626Upgradeable, IERC4626) whenNotPaused returns (uint256) {
        VaultStorage storage $ = VaultLib._getVaultStorage();

        if ($.state == State.Closed && claimableRedeemRequest(0, controller) == 0) {
            uint16 exitRate = FeeLib.feeRates().exitRate;
            uint256 exitFeeShares = FeeLib.computeFee(shares, exitRate);
            uint256 assets = _convertToAssets(shares - exitFeeShares, Math.Rounding.Floor);
            FeeLib.takeFees(exitFeeShares, FeeType.Exit, exitRate, 0);
            _withdraw(msg.sender, receiver, controller, assets, shares); // sync
            return assets;
        } else {
            if (controller != msg.sender) {
                // msg.sender must be an operator or super operator
                if (!isOperatorOrSuperOperator(controller, msg.sender)) {
                    revert ERC7540InvalidOperator();
                }
                // operator must be whitelisted
                // if (!isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
            }
            return _redeem(shares, receiver, controller);
        }
    }

    /// @dev override ERC4626 synchronous withdraw; called only when vault is closed
    /// @param caller The address of the caller.
    /// @param receiver The address of the receiver of the assets.
    /// @param owner The address of the owner of the shares.
    /// @param assets The amount of assets to withdraw.
    /// @param shares The amount of shares to burn.
    function _withdraw(
        address caller,
        address receiver,
        address owner,
        uint256 assets,
        uint256 shares
    ) internal virtual override {
        // when the super operator initiates the withdraw call, we don't check the whitelist
        if (!RolesLib.isSuperOperator(owner, msg.sender)) {
            if (!isAllowed(owner)) revert AddressNotAllowed(owner);
            if (!isAllowed(receiver)) revert AddressNotAllowed(receiver);
            if (!isAllowed(msg.sender)) revert AddressNotAllowed(msg.sender);
        }
        if (caller != owner && !isOperatorOrSuperOperator(owner, caller)) {
            _spendAllowance(owner, caller, shares);
        }

        ERC7540Lib._getERC7540Storage().totalAssets -= assets;

        _burn(owner, shares);

        IERC20(asset()).safeTransfer(receiver, assets);

        emit Withdraw(caller, receiver, owner, assets, shares);
    }

    /// @notice Claims all available shares for a list of controller addresses.
    /// @dev Iterates over each controller address, checks for claimable deposits, and claims them on their behalf.
    /// @param controllers The list of controller addresses for which to claim shares.
    function claimSharesOnBehalf(
        address[] memory controllers
    ) external onlySafe {
        for (uint256 i = 0; i < controllers.length; i++) {
            address controller = controllers[i];
            if (isSubAccount(controller)) revert ManualClaimRequired(controller);
            uint256 claimable = claimableDepositRequest(0, controller);
            if (claimable > 0) {
                _deposit(claimable, controller, controller);
            }
        }
    }

    /// @notice Claims all available assets for a list of controller addresses.
    /// @dev Iterates over each controller address, checks for claimable redeems, and redeems them on their behalf.
    /// @param controllers The list of controller addresses for which to claim assets.
    function claimAssetsOnBehalf(
        address[] memory controllers
    ) external onlySafe {
        for (uint256 i = 0; i < controllers.length; i++) {
            address controller = controllers[i];
            if (isSubAccount(controller)) revert ManualClaimRequired(controller);
            uint256 claimable = claimableRedeemRequest(0, controller);
            if (claimable > 0) {
                // we do not allow the claim of assets of a not allowed controller, even by the Safe.
                if (!isAllowed(controller)) revert AddressNotAllowed(controller);
                _redeem(claimable, controller, controller);
            }
        }
    }

    ///////////////////////////////////////////////////////
    // ## VALUATION UPDATING AND SETTLEMENT FUNCTIONS ## //
    ///////////////////////////////////////////////////////

    /// @notice Function to update the total assets lifespan.
    /// @param lifespan The lifespan of the total assets.
    function updateTotalAssetsLifespan(
        uint128 lifespan
    ) external onlySafe {
        ERC7540Lib.updateTotalAssetsLifespan(lifespan);
    }

    /// @notice Function to propose a new valuation for the vault.
    /// @notice It can only be called by the valuation manager.
    /// @param _newTotalAssets The new total assets of the vault.
    function updateNewTotalAssets(
        uint256 _newTotalAssets
    ) public onlyValuationManager {
        if (VaultLib._getVaultStorage().state == State.Closed) {
            revert Closed();
        }

        // if totalAssets is not expired yet it means sync operations are allowed
        // in this case we do not allow the valuation manager to propose a new nav
        // he must call expireTotalAssets first.
        if (isTotalAssetsValid()) {
            revert ValuationUpdateNotAllowed();
        }

        uint256 oneShare = 10 ** decimals();
        uint256 currentPps = convertToAssets(oneShare);
        uint256 nextPps = oneShare.mulDiv(
            _newTotalAssets + 1, totalSupply() + 10 ** ERC7540Lib.decimalsOffset(), Math.Rounding.Floor
        );

        uint256 lastFeeTime = FeeLib._getFeeManagerStorage().lastFeeTime;
        uint256 timePastSinceLastValuationUpdate = block.timestamp - lastFeeTime;
        // check that the new total assets respect the guardrails
        // for the first newTotalAssets update (lastFeeTime == 0), we do not check guardrails compliance.
        if (lastFeeTime != 0 && !isCompliant(currentPps, nextPps, timePastSinceLastValuationUpdate)) {
            revert GuardrailsViolation();
        }

        ERC7540Lib.updateNewTotalAssets(_newTotalAssets);
    }

    /// @notice Function for the security council to update the total assets without guardrails.
    /// @notice It can only be called by the security council.
    /// @param _newTotalAssets The new total assets of the vault.
    function securityCouncilUpdateTotalAssets(
        uint256 _newTotalAssets
    ) public onlySecurityCouncil {
        if (VaultLib._getVaultStorage().state == State.Closed) {
            revert Closed();
        }

        if (isTotalAssetsValid()) {
            revert ValuationUpdateNotAllowed();
        }

        ERC7540Lib.updateNewTotalAssets(_newTotalAssets);
    }

    /// @notice Applies the proposed valuation, takes fees and settles the requests selected by `mode` and the picks.
    /// @dev Unusable when paused, protected by whenNotPaused in updateTotalAssets. Reverts if the safe cannot fund
    /// the pending redeem batch with `Redeem` or `Both`.
    /// @param _newTotalAssets The proposed total assets.
    /// @param mode The requests to settle.
    /// @param depositPicks Standby deposit requests to settle, in strictly ascending controller order.
    /// @param redeemPicks Standby redeem requests to settle, in strictly ascending controller order.
    function settle(
        uint256 _newTotalAssets,
        SettleMode mode,
        DepositPick[] calldata depositPicks,
        RedeemPick[] calldata redeemPicks
    ) external onlySafe onlyOpen {
        ERC7540Lib.settle(_newTotalAssets, mode, depositPicks, redeemPicks);
    }

    /// @notice Proposes a new valuation measured at a reference, instead of a total assets value for now.
    /// @notice It can only be called by the valuation manager.
    /// @dev The valuation does not need to be expired: sync operations stay open until the settlement.
    /// @param referenceTotalAssets The vault's total assets when the valuation was measured.
    /// @param _newTotalAssets The valuation measured at that moment, before fees.
    /// @param referenceTimestamp The timestamp of the block the valuation was measured at.
    function proposeTotalAssetsWithReference(
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets,
        uint256 referenceTimestamp
    ) public onlyValuationManager {
        if (VaultLib._getVaultStorage().state == State.Closed) {
            revert Closed();
        }

        uint256 lastFeeTime = FeeLib._getFeeManagerStorage().lastFeeTime;
        uint256 _totalAssets = totalAssets();
        if (
            lastFeeTime != 0
                && !isCompliant(
                    _totalAssets + 1,
                    ERC7540Lib._appliedTotalAssets(_totalAssets, referenceTotalAssets, _newTotalAssets) + 1,
                    block.timestamp - lastFeeTime
                )
        ) {
            revert GuardrailsViolation();
        }

        ERC7540Lib.proposeTotalAssetsWithReference(referenceTotalAssets, _newTotalAssets, referenceTimestamp);
    }

    /// @notice Same as `proposeTotalAssetsWithReference`, without the guardrails check.
    /// @notice It can only be called by the security council.
    /// @param referenceTotalAssets The vault's total assets when the valuation was measured.
    /// @param _newTotalAssets The valuation measured at that moment, before fees.
    /// @param referenceTimestamp The timestamp of the block the valuation was measured at.
    function securityCouncilProposeTotalAssetsWithReference(
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets,
        uint256 referenceTimestamp
    ) public onlySecurityCouncil {
        if (VaultLib._getVaultStorage().state == State.Closed) {
            revert Closed();
        }

        ERC7540Lib.proposeTotalAssetsWithReference(referenceTotalAssets, _newTotalAssets, referenceTimestamp);
    }

    /// @notice Same as `settle`, for a valuation proposed against a reference.
    /// @param referenceTotalAssets The proposed reference.
    /// @param _newTotalAssets The proposed valuation.
    /// @param mode The requests to settle.
    /// @param depositPicks Standby deposit requests to settle, in strictly ascending controller order.
    /// @param redeemPicks Standby redeem requests to settle, in strictly ascending controller order.
    function settleWithReference(
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets,
        SettleMode mode,
        DepositPick[] calldata depositPicks,
        RedeemPick[] calldata redeemPicks
    ) external onlySafe onlyOpen {
        ERC7540Lib.settle(
            ERC7540Lib.proposalWithReferenceToNewTotalAssets(referenceTotalAssets, _newTotalAssets),
            mode,
            depositPicks,
            redeemPicks
        );
    }

    /// @notice Switches the redeem cherry-pick mode. Switching it on requires an open vault.
    /// @param enabled The new mode.
    function setRedeemCherryPickMode(
        bool enabled
    ) external onlySafe {
        ERC7540Lib.setRedeemCherryPickMode(enabled);
    }

    /// @notice Switches the deposit cherry-pick mode. Switching it on requires an open vault.
    /// @param enabled The new mode.
    function setDepositCherryPickMode(
        bool enabled
    ) external onlySafe {
        ERC7540Lib.setDepositCherryPickMode(enabled);
    }

    /////////////////////////////
    // ## MAX CAP FUNCTIONS ## //
    /////////////////////////////

    /// @notice Returns the maximum deposit cap for the vault
    /// @return The current max cap in asset units
    function maxCap() external view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().maxCap;
    }

    /// @notice Updates the maximum deposit cap for the vault
    /// @param _maxCap The new max cap in asset units
    function updateMaxCap(
        uint256 _maxCap
    ) external onlySafe {
        _updateMaxCap(_maxCap);
    }

    /// @notice Returns the smallest sync deposit, and the smallest pending deposit request.
    /// @return The current minimum deposit in asset units.
    function minDeposit() external view returns (uint256) {
        return ERC7540Lib._getERC7540Storage().minDeposit;
    }

    /// @notice Updates the minimum deposit; 0 disables it.
    /// @param _minDeposit The new minimum deposit in asset units.
    function updateMinDeposit(
        uint256 _minDeposit
    ) external onlySafe {
        ERC7540.ERC7540Storage storage $ = ERC7540Lib._getERC7540Storage();
        emit MinDepositUpdated({previousMinDeposit: $.minDeposit, minDeposit: _minDeposit});
        $.minDeposit = _minDeposit;
    }

    //////////////////////////
    // ## SYNC MODE ## //
    //////////////////////////

    /// @notice Updates the sync mode for the vault.
    /// @param _mode The new sync mode.
    /// @dev Can only be called by the safe. Reverts if the vault is in async-only mode.
    function setSyncMode(
        SyncMode _mode
    ) external onlySafe {
        ERC7540Lib.setSyncMode(_mode);
    }

    /// @notice Returns the current sync mode
    /// @return The current SyncMode enum value
    function syncMode() public view returns (SyncMode) {
        return ERC7540Lib._getERC7540Storage().syncMode;
    }

    ////////////////////////////
    // ## LIQUIDITY BUFFER ## //
    ////////////////////////////

    /// @notice Sets the ERC4626 vault sync redeems pull liquidity from. The zero address disables the unwind.
    /// @dev The liquidity account must approve the vault on the buffer's shares.
    function setLiquidityBuffer(
        address buffer
    ) external onlySafe {
        UnwindLib.setLiquidityBuffer(buffer);
    }

    /// @notice Returns the liquidity buffer, zero when disabled.
    function liquidityBuffer() external view returns (address) {
        return address(UnwindLib._getUnwindStorage().liquidityBuffer);
    }

    /// @notice Sets the account sync redeems are paid from. The zero address restores the default: the safe.
    /// @dev The account must approve the vault on the underlying asset and on the buffer's shares.
    function setLiquidityAccount(
        address account
    ) external onlySafe {
        UnwindLib.setLiquidityAccount(account);
    }

    /// @notice Returns the account sync redeems are paid from: the safe unless another one is set.
    function liquidityAccount() external view returns (address) {
        return UnwindLib.liquidityAccount();
    }

    /////////////////////////////
    // ## CLOSING FUNCTIONS ## //
    /////////////////////////////

    /// @notice Initiates the closing of the vault. Can only be called by the owner.
    function initiateClosing() external onlyOwner onlyOpen {
        VaultLib.initiateClosing();
    }

    /// @notice Closes the vault, only redemption and withdrawal are allowed after this. Can only be called by the safe.
    /// @dev Users can still requestDeposit but it can't be settled.
    function close(
        uint256 _newTotalAssets
    ) external onlySafe onlyClosing {
        VaultLib.close(_newTotalAssets);
    }

    /// @notice Same as `close`, for a final valuation proposed against a reference.
    /// @param referenceTotalAssets The proposed reference.
    /// @param _newTotalAssets The proposed final valuation.
    function closeWithReference(
        uint256 referenceTotalAssets,
        uint256 _newTotalAssets
    ) external onlySafe onlyClosing {
        VaultLib.close(ERC7540Lib.proposalWithReferenceToNewTotalAssets(referenceTotalAssets, _newTotalAssets));
    }

    /////////////////////////////////
    // ## PAUSABILITY FUNCTIONS ## //
    /////////////////////////////////

    /// @notice Halts core operations of the vault. Can only be called by the owner.
    /// @notice Core operations include deposit, redeem, withdraw, any type of request, settles deposit and redeem and
    /// newTotalAssets update.
    function pause() public onlyOwner {
        _pause();
    }

    /// @notice Resumes core operations of the vault. Can only be called by the owner.
    function unpause() public onlyOwner {
        _unpause();
    }

    /// @notice Expires the total assets, disabling sync deposits.
    /// @dev Can only be called by the safe.
    function expireTotalAssets() public onlySafe {
        uint128 oldExpiration = ERC7540Lib._getERC7540Storage().totalAssetsExpiration;
        ERC7540Lib._getERC7540Storage().totalAssetsExpiration = 0;
        emit TotalAssetsExpirationUpdated(oldExpiration, 0);
    }

    /// @notice Resets the high water mark to the current price per share.
    /// @dev Can only be called by the safe and only if allowHighWaterMarkReset was set to true at initialization.
    function resetHighWaterMark() external onlySafe {
        FeeLib.resetHighWaterMark();
    }

    ////////////////////////////////
    // ## ASYNC-ONLY FUNCTIONS ## //
    ////////////////////////////////

    /// @notice Permanently gives up the capacity to make the vault synchronous.
    /// @dev Can only be called by the owner. Once called, totalAssets will always be
    ///      considered invalid, effectively making the vault async-only forever.
    function activateAsyncOnly() external onlyOwner {
        ERC7540Lib.setAsyncOnly();
    }

    ////////////////////////////////
    //   MAX FUNCTIONS OVERRIDE   //
    ////////////////////////////////

    /// @notice Returns the maximum redeemable shares for a controller.
    /// @param controller The controller.
    /// @return shares The maximum redeemable shares.
    /// @dev When the vault is closed, users may claim there assets (erc7540.redeem style) or redeem there assets in a
    /// sync manner.
    /// this is why when they have nothing to claim and the vault is closed, we return their shares balance
    function maxRedeem(
        address controller
    ) public view override(IERC4626, ERC4626Upgradeable) returns (uint256) {
        if (paused()) return 0;
        uint256 shares = claimableRedeemRequest(0, controller);
        if (shares == 0 && VaultLib._getVaultStorage().state == State.Closed) {
            // controller has no redeem claimable, we will use the synchronous flow
            return balanceOf(controller);
        }
        return shares;
    }

    /// @notice Returns the amount of assets a controller will get if he redeem.
    /// @param controller The controller.
    /// @dev This is the same philosophy as maxRedeem, except that we take care to convertToAssets the value before
    /// returning it
    /// @return assets the maximum amount of assets to withdraw
    function maxWithdraw(
        address controller
    ) public view override(IERC4626, ERC4626Upgradeable) returns (uint256 assets) {
        return ERC7540Lib.maxWithdraw(controller);
    }

    /// @notice Returns the maximum amount of assets a controller can use to claim shares.
    /// @param  controller address to check
    /// @dev    If the contract is paused no deposit/claims are possible.
    function maxDeposit(
        address controller
    ) public view override(IERC4626, ERC4626Upgradeable) returns (uint256) {
        if (paused()) return 0;
        return claimableDepositRequest(0, controller);
    }

    /// @notice Returns the maximum amount of shares a controller can get by claiming a deposit request.
    /// @param controller The controller.
    /// @dev    If the contract is paused no deposit/claims are possible.
    /// @dev    We read the claimableDepositRequest of the controller then convert it to shares using the
    /// convertToShares of the related epochId.
    /// @return The maximum amount of shares to get.
    function maxMint(
        address controller
    ) public view override(IERC4626, ERC4626Upgradeable) returns (uint256) {
        if (paused()) return 0;
        uint40 lastDepositId = ERC7540Lib._getERC7540Storage().lastDepositRequestId[controller];
        uint256 claimable = claimableDepositRequest(lastDepositId, controller);
        uint256 shares = convertToShares(claimable, lastDepositId);
        // the maximum amount of shares a controller can claim is the normal claimable amount minus the entry fee
        shares -= FeeLib.computeFee(shares, ERC7540Lib.getSettlementEntryFeeRate(lastDepositId));
        return shares;
    }

    /// @notice Returns the amount of shares a controller can get by depositing assets in a synchronous fashion.
    /// @param assets The amount of assets to deposit.
    /// @return shares The amount of shares to get after fees.
    function previewSyncDeposit(
        uint256 assets
    ) public view returns (uint256 shares) {
        return VaultLib.previewSyncDeposit(assets);
    }

    /// @notice Returns the amount of assets a controller would get by redeeming shares in a synchronous fashion
    /// @param shares The amount of shares to redeem
    /// @return assets The amount of assets after fees (exit fee + haircut)
    function previewSyncRedeem(
        uint256 shares
    ) public view returns (uint256 assets) {
        return VaultLib.previewSyncRedeem(shares);
    }

    /// @notice Checks if the total assets valuation is still valid (not expired)
    /// @return True if the total assets have not expired
    function isTotalAssetsValid() public view returns (bool) {
        return ERC7540Lib.isTotalAssetsValid();
    }

    /// @notice Checks if an account is allowed to interact with the vault based on access controls
    /// @param account The address to check
    /// @return True if the account is allowed
    function isAllowed(
        address account
    ) public view override(ERC7540, Accessable) returns (bool) {
        return Accessable.isAllowed(account);
    }

    /// @notice Returns the address of the safe (asset custodian)
    /// @return The safe address
    function safe() public view override returns (address) {
        return RolesLib._getRolesStorage().safe;
    }

    /////////////////////////////
    // ## METADATA FUNCTIONS ## //
    /////////////////////////////

    /// @notice Returns the version of the vault implementation
    /// @return The version string
    function version() public pure returns (string memory) {
        return "v1.0.0";
    }

    /////////////////////////////
    // ## ERC20 FUNCTIONS ## //
    /////////////////////////////

    /// @notice Updates the ERC20 name of the vault.
    /// @param newName The new name to use for the vault token.
    /// @dev Only the owner can call this function.
    function updateName(
        string memory newName
    ) external onlyOwner {
        ERC20Lib.updateName(newName);
    }

    /// @notice Updates the ERC20 symbol of the vault.
    /// @param newSymbol The new symbol to use for the vault token.
    /// @dev Only the owner can call this function.
    function updateSymbol(
        string memory newSymbol
    ) external onlyOwner {
        ERC20Lib.updateSymbol(newSymbol);
    }
}
