// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {AccessMode, FeeType, State, SyncMode, TransferMode} from "./Enums.sol";
import {Rates} from "./Struct.sol";
import {Guardrails} from "./Struct.sol";

// ********************* VAULT ********************* //

/// @notice Emitted when a referral is made.
/// @param referral The address of the referral.
/// @param owner The address of the owner making the referral.
/// @param requestId The ID of the associated request.
/// @param assets The amount of assets involved in the referral.
event Referral(address indexed referral, address indexed owner, uint256 indexed requestId, uint256 assets);

/// @notice Emitted when the state of the vault is updated.
/// @param state The new state of the vault. Either Open, Closing or Close.
event StateUpdated(State state);

/// @notice Emitted when a deposit settlement is processed
/// @param epochId The epoch identifier for the settlement
/// @param settledId The unique settlement identifier
/// @param totalAssets The total assets after settlement
/// @param totalSupply The total share supply after settlement
/// @param assetsDeposited The amount of assets deposited in this settlement
/// @param sharesMinted The amount of shares minted in this settlement
event SettleDeposit(
    uint40 indexed epochId,
    uint40 indexed settledId,
    uint256 totalAssets,
    uint256 totalSupply,
    uint256 assetsDeposited,
    uint256 sharesMinted
);

/// @notice Emitted when a redeem settlement is processed
/// @param epochId The epoch identifier for the settlement
/// @param settledId The unique settlement identifier
/// @param totalAssets The total assets after settlement
/// @param totalSupply The total share supply after settlement
/// @param assetsWithdrawed The amount of assets withdrawn in this settlement
/// @param sharesBurned The amount of shares burned in this settlement
event SettleRedeem(
    uint40 indexed epochId,
    uint40 indexed settledId,
    uint256 totalAssets,
    uint256 totalSupply,
    uint256 assetsWithdrawed,
    uint256 sharesBurned
);

// ********************* WHITELISTABLE ********************* //

/// @notice Emitted when a whitelist entry is updated.
/// @param account The address of the account being updated.
/// @param authorized Indicates whether the account is authorized (true) or not (false).
event WhitelistUpdated(address indexed account, bool authorized);

/// @notice Emitted when a blacklist entry is updated.
/// @param account The address of the account being updated.
/// @param blacklisted Indicates whether the account is blacklisted (true) or not (false).
event BlacklistUpdated(address indexed account, bool blacklisted);

/// @notice Emitted when the whitelist is disabled.
event WhitelistDisabled();

/// @notice Emitted when the external sanctions list is updated.
/// @param oldExternalSanctionList The old external sanctions list.
/// @param newExternalSanctionList The new external sanctions list.
event ExternalSanctionsListUpdated(address oldExternalSanctionList, address newExternalSanctionList);

// ********************* ROLES ********************* //

/// @notice Emitted when the whitelist manager role is updated.
/// @param oldManager The address of the old whitelist manager.
/// @param newManager The address of the new whitelist manager.
event WhitelistManagerUpdated(address oldManager, address newManager);

/// @notice Emitted when the fee receiver role is updated.
/// @param oldReceiver The address of the old fee receiver.
/// @param newReceiver The address of the new fee receiver.
event FeeReceiverUpdated(address oldReceiver, address newReceiver);

/// @notice Emitted when the Valuation manager role is updated.
/// @param oldManager The address of the old Valuation manager.
/// @param newManager The address of the new Valuation manager.
event ValuationManagerUpdated(address oldManager, address newManager);

/// @notice Emitted when the safe role is updated.
/// @param oldSafe The address of the old safe.
/// @param newSafe The address of the new safe.
event SafeUpdated(address oldSafe, address newSafe);

/// @notice Emitted when the security council role is updated.
/// @param oldSecurityCouncil The address of the old security council.
/// @param newSecurityCouncil The address of the new security council.
event SecurityCouncilUpdated(address oldSecurityCouncil, address newSecurityCouncil);

/// @notice Emitted when the master operator role is updated.
/// @param oldSuperOperator The address of the old master operator.
/// @param newSuperOperator The address of the new master operator.
event SuperOperatorUpdated(address oldSuperOperator, address newSuperOperator);

/// @notice Emitted when the safe address update is permanently locked.
/// @param safe The address of the safe at the time of locking.
event SafeLocked(address safe);

/// @notice Emitted when the super operator update is permanently locked.
/// @param superOperator The address of the super operator at the time of locking.
event SuperOperatorLocked(address superOperator);

// ********************* FEE_MANAGER ********************* //

/// @notice Emitted when the rates are updated.
/// @param oldRates The new rates.
/// @param newRate The new rates.
/// @param timestamp The timestamp at which the update will take effect.
event RatesUpdated(Rates oldRates, Rates newRate, uint256 timestamp);

/// @notice Emitted when the highWaterMark is updated.
/// @param oldHighWaterMark The old highWaterMark.
/// @param newHighWaterMark The new highWaterMark.
event HighWaterMarkUpdated(uint256 oldHighWaterMark, uint256 newHighWaterMark);

/// @notice Emitted when a fee is taken from the vault.
/// @param feeType The type of fee being taken.
/// @param shares The number of shares minted as fees.
/// @param rate The fee rate applied.
/// @param contextId The settleId for settlement fees (0 if not relevant).
/// @param managerShares The shares minted to the manager.
/// @param protocolShares The shares minted to the protocol.
event FeeTaken(
    FeeType indexed feeType,
    uint256 shares,
    uint16 rate,
    uint40 contextId,
    uint256 managerShares,
    uint256 protocolShares
);

/// @notice Emitted when haircut shares are burned during synchronous redeem.
/// @param owner The address whose shares were subject to haircut.
/// @param shares The number of shares taken as haircut.
/// @param rate The haircut rate applied.
event HaircutTaken(address indexed owner, uint256 shares, uint16 rate);

/// @notice Emitted by a sync redeem with the assets it removes from total assets.
/// @param assetsWithoutHaircut The assets removed, before the haircut.
event SyncRedeemTotalAssets(uint256 assetsWithoutHaircut);

// ********************* ERC7540 ********************* //
/// @notice Emitted when the totalAssets variable is updated.
/// @param totalAssets The new total assets value.
event TotalAssetsUpdated(uint256 totalAssets);

/// @notice Emitted when the newTotalAssets variable is updated.
/// @param totalAssets The new newTotalAssets value.
event NewTotalAssetsUpdated(uint256 totalAssets);

/// @notice Emitted when a valuation proposal freezes the pending requests.
/// @param depositEpochId The deposit epoch after the freeze.
/// @param redeemEpochId The redeem epoch after the freeze.
event RequestsFrozen(uint40 depositEpochId, uint40 redeemEpochId);

/// @notice Emitted when a valuation is proposed as total assets measured at a reference.
/// @param referenceTotalAssets The vault's total assets when the valuation was measured.
/// @param newTotalAssets The valuation measured at that moment, before fees.
event TotalAssetsProposedWithReference(uint256 referenceTotalAssets, uint256 newTotalAssets);

/// @notice Emitted when a deposit request is canceled.
/// @param requestId The ID of the canceled request.
/// @param controller The address of the controller of the canceled request.
event DepositRequestCanceled(uint256 indexed requestId, address indexed controller);

/// @notice Emitted when a redeem request is canceled.
/// @param requestId The ID of the canceled request.
/// @param controller The address of the controller of the canceled request.
/// @param requestedAmount The amount of assets requested in the redeem request.
event RedeemRequestCanceled(uint256 indexed requestId, address indexed controller, uint256 requestedAmount);

/// @notice Emitted when the redeem cherry-pick mode is switched on or off.
/// @param enabled The new mode.
event RedeemCherryPickModeUpdated(bool enabled);

/// @notice A standby redeem request was created or increased.
/// @param controller The request's controller.
/// @param epochId The epoch it joins; the next valuation proposal freezes it.
/// @param shares The shares added.
/// @param totalStandbyShares The pool size after the request.
event StandbyRedeemRequest(
    address indexed controller, uint40 indexed epochId, uint256 shares, uint256 totalStandbyShares
);

/// @notice Emitted for each standby redeem request picked at a settlement.
/// @param controller The controller of the picked request.
/// @param epochId The epoch of the settlement the picked shares join.
/// @param shares The picked shares.
/// @param remainingShares The standby shares left after the pick; 0 for a full pick.
event RedeemRequestPicked(address indexed controller, uint40 indexed epochId, uint256 shares, uint256 remainingShares);

/// @notice Emitted once per settlement with redeem picks, after every RedeemRequestPicked.
/// @param epochId The epoch of the settlement the picked shares join.
/// @param pickedShares The total picked shares added to the redeem batch.
/// @param standbyShares The shares left in the redeem standby pool.
event StandbySharesPicked(uint40 indexed epochId, uint256 pickedShares, uint256 standbyShares);

/// @notice Emitted when the deposit cherry-pick mode is switched on or off.
/// @param enabled The new mode.
event DepositCherryPickModeUpdated(bool enabled);

/// @notice A standby deposit request was created or increased.
/// @param controller The request's controller.
/// @param epochId The epoch it joins; the next valuation proposal freezes it.
/// @param assets The assets added.
/// @param totalStandbyAssets The pool size after the request.
event StandbyDepositRequest(
    address indexed controller, uint40 indexed epochId, uint256 assets, uint256 totalStandbyAssets
);

/// @notice Emitted for each standby deposit request picked at a settlement.
/// @param controller The controller of the picked request.
/// @param epochId The epoch of the settlement the picked assets join.
/// @param assets The picked assets.
/// @param remainingAssets The standby assets left after the pick; 0 for a full pick.
event DepositRequestPicked(address indexed controller, uint40 indexed epochId, uint256 assets, uint256 remainingAssets);

/// @notice Emitted once per settlement with deposit picks, after every DepositRequestPicked.
/// @param epochId The epoch of the settlement the picked assets join.
/// @param pickedAssets The total picked assets added to the deposit batch.
/// @param standbyAssets The assets left in the deposit standby pool.
event StandbyAssetsPicked(uint40 indexed epochId, uint256 pickedAssets, uint256 standbyAssets);

/// @notice Emitted the first time an owner makes a request for one of its sub-accounts.
/// @param owner The account recorded as the owner of its address prefix.
event SubAccountOwnerRegistered(address indexed owner);

/// @notice Emitted when the total assets expiration is updated.
/// @param oldExpiration The previous expiration timestamp.
/// @param newExpiration The new expiration timestamp.
event TotalAssetsExpirationUpdated(uint128 oldExpiration, uint128 newExpiration);

/// @notice Emitted when the lifespan is updated.
/// @param oldLifespan The old lifespan.
/// @param newLifespan The new lifespan.
event TotalAssetsLifespanUpdated(uint128 oldLifespan, uint128 newLifespan);

/// @notice Emitted when shares are pre-minted during vault initialization.
/// @param sender The address that sent the assets to the vault.
/// @param receiver The address that receives the pre-minted shares.
/// @param assets The amount of assets corresponding to the pre-mint.
/// @param shares The amount of shares pre-minted to the receiver.
event PreMint(address indexed sender, address indexed receiver, uint256 assets, uint256 shares);

/// @notice Same as a 4626 Deposit event
/// @param sender The address who gave its assets
/// @param owner The receiver of the shares
/// @param assets Amount of assets deposit
/// @param shares Amount of shares minted to owner
event DepositSync(address indexed sender, address indexed owner, uint256 assets, uint256 shares);

/// @notice Emitted when the transfer mode is updated.
/// @param newMode The new transfer mode.
event TransferModeUpdated(TransferMode newMode);

/// @notice Emitted when the access mode is updated.
/// @param newMode The new access mode (Blacklist or Whitelist).
event AccessModeUpdated(AccessMode newMode);

/// @notice Emitted when the max cap is updated.
/// @param previousMaxCap The previous max cap.
/// @param maxCap The new max cap.
event MaxCapUpdated(uint256 previousMaxCap, uint256 maxCap);

/// @notice Emitted when the minimum deposit is updated.
/// @param previousMinDeposit The previous minimum deposit.
/// @param minDeposit The new minimum deposit.
event MinDepositUpdated(uint256 previousMinDeposit, uint256 minDeposit);

/// @notice Same as a 4626 Withdraw event
/// @param sender The address who called the withdraw
/// @param receiver The receiver of the assets
/// @param owner The owner of the shares
/// @param assets Amount of assets withdrawn
/// @param shares Amount of shares redeemed
event WithdrawSync(
    address indexed sender, address indexed receiver, address indexed owner, uint256 assets, uint256 shares
);

/// @notice Emitted when the vault is set to async-only.
event AsyncOnlyActivated();

// ********************* GUARDRAILS_MANAGER ********************* //

/// @notice Emitted when the guardrails are updated.
/// @param oldGuardrails The old guardrails.
/// @param newGuardrails The new guardrails.
event GuardrailsUpdated(Guardrails oldGuardrails, Guardrails newGuardrails);

/// @notice Emitted when the activated status of the guardrails is updated.
/// @param activated The new activated status.
event GuardrailsStatusUpdated(bool activated);

// ********************* ERC20 ********************* //

/// @notice Emitted when the name of the ERC20 token is updated.
/// @param previousName The previous name of the ERC20 token.
/// @param newName The new name of the ERC20 token.
event NameUpdated(string previousName, string newName);

/// @notice Emitted when the symbol of the ERC20 token is updated.
/// @param previousSymbol The previous symbol of the ERC20 token.
/// @param newSymbol The new symbol of the ERC20 token.
event SymbolUpdated(string previousSymbol, string newSymbol);

/// @notice Emitted when the sync mode is updated.
/// @param oldMode The previous sync mode.
/// @param newMode The new sync mode.
event SyncModeUpdated(SyncMode oldMode, SyncMode newMode);

// ********************* UNWIND ********************* //

/// @notice Emitted when the liquidity buffer is updated.
/// @param oldBuffer The previous liquidity buffer.
/// @param newBuffer The new liquidity buffer.
event LiquidityBufferUpdated(address indexed oldBuffer, address indexed newBuffer);

/// @notice Emitted when the liquidity account is updated.
/// @param oldAccount The previous liquidity account, zero for the safe.
/// @param newAccount The new liquidity account, zero for the safe.
event LiquidityAccountUpdated(address indexed oldAccount, address indexed newAccount);

/// @notice Emitted when a sync redeem pulls liquidity from the buffer.
/// @param buffer The liquidity buffer.
/// @param account The liquidity account: owner of the buffer shares and receiver of the assets.
/// @param assets The assets received by the liquidity account.
/// @param shares The buffer shares taken from the liquidity account.
event PositionUnwound(address indexed buffer, address indexed account, uint256 assets, uint256 shares);
