// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {FeeType, State} from "./Enums.sol";

// ********************* VAULT ********************* //

/// @notice Indicates that the vault is not Open. It's either Closing or Closed.
/// @param currentState The current state of the vault.
error NotOpen(State currentState);

/// @notice Indicates that the vault is not in the process of closing. It's either Open or Closed.
/// @param currentState The current state of the vault.
error NotClosing(State currentState);

/// @notice Indicates that the vault is Closed.
error Closed();

/// @notice No new valuation proposition is allowed
error ValuationUpdateNotAllowed();

/// @notice Indicates that the vault initialization failed.
error VaultInitializationFailed();

// ********************* ERC7540 ********************* //

/// @notice Indicates that preview deposit is disabled.
error ERC7540PreviewDepositDisabled();

/// @notice Indicates that preview mint is disabled.
error ERC7540PreviewMintDisabled();

/// @notice Indicates that preview redeem is disabled.
error ERC7540PreviewRedeemDisabled();

/// @notice Indicates that preview withdraw is disabled.
error ERC7540PreviewWithdrawDisabled();

/// @notice Indicates that only one request is allowed per settlement period.
error OnlyOneRequestAllowed();

/// @notice Indicates that the specified request is not cancelable.
/// @param requestId The ID of the request that cannot be canceled.
error RequestNotCancelable(uint256 requestId);

/// @notice Indicates that the pick list is not in strictly ascending controller order.
error PicksNotSorted();

/// @notice Indicates a pick of zero shares or assets.
/// @param controller The controller of the pick.
error ZeroPick(address controller);

/// @notice Indicates a pick of a standby request made after the last valuation proposal.
/// @param controller The controller of the pick.
error PickNotFrozen(address controller);

/// @notice Indicates a pick above the controller's standby amount.
/// @param controller The controller of the pick.
/// @param shares The picked shares, or assets for a deposit pick.
/// @param standbyShares The controller's standby amount.
error PickExceedsStandby(address controller, uint256 shares, uint256 standbyShares);

/// @notice Indicates a pick with no frozen epoch to join.
error NoFrozenEpoch();

/// @notice Indicates picks passed with a settle mode that does not settle their side.
error PicksNotAllowed();

/// @notice Indicates that the safe cannot fund the pending redeem batch.
error InsufficientSafeAssets();

/// @notice Indicates that the pending claim of `controller` must be made by hand: a request only auto-claims for its
/// own controller, and the safe never claims a sub-account on its behalf.
/// @param controller The controller with the pending claim.
error ManualClaimRequired(address controller);

/// @notice Indicates an invalid operator for ERC7540 operations.
error ERC7540InvalidOperator();

/// @notice Indicates that the specified request ID is not claimable.
error RequestIdNotClaimable();

/// @notice Indicates that depositing a native token is not allowed.
error CantDepositNativeToken();

/// @notice Indicates that a new total assets value was not provided by the valuation manager.
error NewTotalAssetsMissing();

/// @notice Indicates that the new total assets value is not the one expected.
error WrongNewTotalAssets();

/// @notice Indicates that no referenced total assets proposal is pending.
error TotalAssetsProposalWithReferenceMissing();

/// @notice Indicates that the values passed differ from the pending referenced proposal.
error WrongTotalAssetsProposalWithReference();

/// @notice Indicates that the reference of a proposal is older than the last settlement, or in the future.
error InvalidReferenceTimestamp();

/// @notice Indicates that the proposed loss exceeds the total assets left in the vault.
error LossExceedsTotalAssets();

/// @notice Indicates that the total assets value is expired.
error TotalAssetsExpired();

/// @notice Indicates that the max cap is reached.
error MaxCapReached();

/// @notice Indicates that a deposit is below the vault's minimum deposit.
error BelowMinDeposit();

/// @notice Indicates that the sync operation is not allowed by the current sync mode.
error SyncOperationNotAllowed();

/// @notice Only asynchronous operations are allowed.
error AsyncOnly();

/// @notice Indicates that the redeemed assets are below the minimum requested.
/// @param assets The actual assets after fees.
/// @param minimumAssets The minimum assets requested by the caller.
error BelowMinimumAssets(uint256 assets, uint256 minimumAssets);

/// @notice Indicates that the controller is invalid.
/// @param controller The address of the controller.
error InvalidController(address controller);

/// @notice Indicates that the receiver is invalid.
/// @param receiver The address of the receiver.
error InvalidReceiver(address receiver);

// ********************* FEE MANAGER ********************* //

/// @notice Indicates that the provided rate exceeds the maximum allowed rate.
/// @param maxRate The maximum allowable rate.
error AboveMaxRate(uint256 maxRate);

/// @notice Indicates that the fee rate cannot be increased and must only decrease.
/// @param currentRate The current fee rate in basis points.
/// @param newRate The new fee rate in basis points.
/// @param feeType The type of fee rate that cannot be increased.
error RateCanOnlyDecrease(uint256 currentRate, uint256 newRate, FeeType feeType);

/// @notice Indicates that high water mark reset is not allowed for this vault.
error HighWaterMarkResetNotAllowed();

// ********************* ROLES ********************* //

/// @notice Indicates that the caller is not a safe address.
/// @param safe The address of the safe.
error OnlySafe(address safe);

/// @notice Indicates that the caller is not the whitelist manager.
/// @param whitelistManager The address of the whitelist manager.
error OnlyWhitelistManager(address whitelistManager);

/// @notice Indicates that the caller is not the valuation manager.
/// @param valuationManager The address of the valuation manager.
error OnlyValuationManager(address valuationManager);

/// @notice Indicates that the caller is not the security council.
/// @param securityCouncil The address of the security council.
error OnlySecurityCouncil(address securityCouncil);

/// @notice The safe address is permanently locked and cannot be updated.
error SafeUpdateLocked();

/// @notice The super operator is permanently locked and cannot be updated.
error SuperOperatorUpdateLocked();

// ********************* WHITELISTABLE ********************* //

/// @notice Indicates that the address is not allowed to do the operation.
/// @param _address The address that is not allowed to do the operation.
error AddressNotAllowed(address _address);

/// @notice Indicates that the transfer mode forbids this share movement.
error TransfersDisabled();

// ********************* GUARDRAILS ********************* //

/// @notice Indicates that the new total assets value is not compliant with the guardrails.
error GuardrailsViolation();

/// @notice Indicates that the lower rate cannot be set to the minimum value of int256.
error LowerRateCannotBeInt256Min();

// ********************* UNWIND ********************* //

/// @notice The liquidity buffer is the vault itself, the liquidity account, or has a different underlying asset.
/// @param buffer The rejected liquidity buffer.
error InvalidLiquidityBuffer(address buffer);

/// @notice The liquidity account is the vault itself, its pending silo or the liquidity buffer.
/// @param account The rejected liquidity account.
error InvalidLiquidityAccount(address account);
