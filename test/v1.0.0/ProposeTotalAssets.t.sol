// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {SettleMode, State, SyncMode} from "@src/v1.0.0/primitives/Enums.sol";
import {Guardrails} from "@src/v1.0.0/primitives/Struct.sol";

/// @dev Covers the referenced proposal flow and how it coexists with the total assets flow. The total assets flow
/// itself is covered by the rest of the suite, unchanged.
contract TestProposeTotalAssets is BaseTest {
    uint256 constant NONE = type(uint256).max;

    /// @dev Deploys a vault and settles a first deposit at 1:1. The valuation is valid afterwards (sync is open).
    function seed(
        uint8 decimals_
    ) internal {
        seed(decimals_, 0);
    }

    function seed(
        uint8 decimals_,
        uint16 managementRate
    ) internal {
        enableWhitelist = false;
        _useMockUnderlying(decimals_);
        setUpVault(0, managementRate, 0);
        vm.prank(vault.safe());
        vault.updateTotalAssetsLifespan(1000);
        dealAndApprove(user1.addr);
        requestDeposit(assetBalance(user1.addr), user1.addr);
        updateAndSettle(0);
        // a reference must be later than the last settlement
        vm.warp(block.timestamp + 1);
    }

    /// @dev Same as `seed`, with user1 holding its shares and sync open both ways.
    function seedWindow() internal {
        seed(6);
        uint256 claimable = vault.claimableDepositRequest(0, user1.addr);
        vm.prank(user1.addr);
        vault.deposit(claimable, user1.addr);
        vm.prank(vault.safe());
        vault.setSyncMode(SyncMode.Both);
    }

    function propose(
        uint256 ref,
        uint256 newTotalAssets
    ) internal {
        vm.prank(vault.valuationManager());
        vault.proposeTotalAssetsWithReference(ref, newTotalAssets, block.timestamp);
    }

    function councilPropose(
        uint256 ref,
        uint256 newTotalAssets
    ) internal {
        vm.prank(vault.securityCouncil());
        vault.securityCouncilProposeTotalAssetsWithReference(ref, newTotalAssets, block.timestamp);
    }

    function settleProposal(
        uint256 ref,
        uint256 newTotalAssets
    ) internal {
        dealAmountAndApprove(vault.safe(), vault.totalAssets() + newTotalAssets);
        vm.prank(vault.safe());
        vault.settleWithReference(ref, newTotalAssets, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function initiateClosing() internal {
        vm.prank(vault.owner());
        vault.initiateClosing();
    }

    function closeProposal(
        uint256 ref,
        uint256 newTotalAssets
    ) internal {
        dealAmountAndApprove(vault.safe(), vault.totalAssets() + newTotalAssets);
        vm.prank(vault.safe());
        vault.closeWithReference(ref, newTotalAssets);
    }

    function expireTotalAssets() internal {
        vm.prank(vault.safe());
        vault.expireTotalAssets();
    }

    /// @dev Requires an open vault.
    function assertNoProposal() internal {
        vm.prank(vault.safe());
        vm.expectRevert(TotalAssetsProposalWithReferenceMissing.selector);
        vault.settleWithReference(0, 0, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    /// @dev Settles the proposal to prove it is the pending one, then rolls the state back.
    function assertProposal(
        uint256 ref,
        uint256 newTotalAssets
    ) internal {
        uint256 snapshot = vm.snapshotState();
        if (vault.state() == State.Closing) closeProposal(ref, newTotalAssets);
        else settleProposal(ref, newTotalAssets);
        vm.revertToState(snapshot);
    }

    function syncDeposit(
        address user,
        uint256 assets
    ) internal {
        dealAmountAndApprove(user, assets);
        vm.prank(user);
        vault.syncDeposit(assets, user, address(0));
    }

    // ******************** what the settlement applies ******************** //

    function _appliesTheProposedValuation(
        uint8 decimals_
    ) internal {
        seed(decimals_);
        uint256 ref = vault.totalAssets();
        uint256 newTotalAssets = ref * 11 / 10 + 7;
        propose(ref, newTotalAssets);
        vm.warp(block.timestamp + 1 days);
        settleProposal(ref, newTotalAssets);

        // nothing moved since the reference, so the valuation applies as proposed
        assertEq(vault.totalAssets(), newTotalAssets);
    }

    function test_appliesTheProposedValuation_6Decimals() public {
        _appliesTheProposedValuation(6);
    }

    function test_appliesTheProposedValuation_18Decimals() public {
        _appliesTheProposedValuation(18);
    }

    function test_appliesTheProposedValuation_36Decimals() public {
        _appliesTheProposedValuation(36);
    }

    function test_totalLoss_appliesZeroTotalAssets() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        councilPropose(ref, 0);
        vm.warp(block.timestamp + 1 days);
        settleProposal(ref, 0);
        assertEq(vault.totalAssets(), 0);
    }

    // ******************** sync in the window ******************** //

    /// @dev 100,000 valued 110,000, then 10,000 deposited before the settlement: the vault holds 120,000.
    function test_syncDepositAfterTheProposal_isKeptAtItsAmount() public {
        seedWindow();
        propose(100_000e6, 110_000e6);
        syncDeposit(user2.addr, 10_000e6);

        settleProposal(100_000e6, 110_000e6);
        assertEq(vault.totalAssets(), 120_000e6);
    }

    /// @dev Same as above, with the deposit between the measure and the proposal.
    function test_syncDepositBeforeTheProposal_isKeptAtItsAmount() public {
        seedWindow();
        uint256 ref = vault.totalAssets();
        syncDeposit(user2.addr, 10_000e6);

        propose(ref, 110_000e6);
        settleProposal(ref, 110_000e6);
        assertEq(vault.totalAssets(), 120_000e6);
    }

    /// @dev 100,000 valued 110,000, then 10,000 redeemed before the settlement: the vault holds 100,000.
    function test_syncRedeemInTheWindow_isSubtractedAtItsAmount() public {
        seedWindow();
        propose(100_000e6, 110_000e6);
        uint256 shares = vault.balanceOf(user1.addr) / 10;
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);
        assertApproxEqAbs(assets, 10_000e6, 1, "sync redeem not at the current price");

        settleProposal(100_000e6, 110_000e6);
        assertEq(vault.totalAssets(), 110_000e6 - assets);
    }

    function testFuzz_syncDepositsInTheWindow_areKeptAtTheirAmount(
        uint256 newTotalAssets,
        uint256 depositBefore,
        uint256 depositAfter
    ) public {
        seedWindow();
        uint256 ref = vault.totalAssets();
        newTotalAssets = bound(newTotalAssets, 0, 10 * ref);
        depositBefore = bound(depositBefore, 1, 1_000_000e6);
        depositAfter = bound(depositAfter, 1, 1_000_000e6);

        syncDeposit(user2.addr, depositBefore);
        councilPropose(ref, newTotalAssets);
        syncDeposit(user2.addr, depositAfter);

        settleProposal(ref, newTotalAssets);
        assertEq(vault.totalAssets(), newTotalAssets + depositBefore + depositAfter);
    }

    /// @dev A loss larger than what sync redeems left in the vault cannot be applied.
    function test_settle_revertsWhenTheLossExceedsTotalAssets() public {
        seedWindow();
        uint256 ref = vault.totalAssets();
        councilPropose(ref, 0);
        uint256 shares = vault.balanceOf(user1.addr) / 10;
        vm.prank(user1.addr);
        vault.syncRedeem(shares, user1.addr, 0);

        vm.prank(vault.safe());
        vm.expectRevert(LossExceedsTotalAssets.selector);
        vault.settleWithReference(ref, 0, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    // ******************** proposal ******************** //

    function test_propose_emitsEventAndStoresTheProposal() public {
        seed(6);
        assertNoProposal();
        uint256 ref = vault.totalAssets();
        uint256 newTotalAssets = ref + 1;

        vm.expectEmit(address(vault));
        emit TotalAssetsProposedWithReference(ref, newTotalAssets);
        propose(ref, newTotalAssets);
        assertProposal(ref, newTotalAssets);

        settleProposal(ref, newTotalAssets);
        assertNoProposal();
        assertEq(vault.newTotalAssets(), NONE, "total assets slot not cleared");
    }

    /// @dev Unlike a total assets proposal, a referenced proposal can be made while the valuation is valid.
    function test_propose_doesNotRequireExpiredValuation() public {
        seed(6);
        assertTrue(vault.isTotalAssetsValid());

        vm.prank(vault.valuationManager());
        vm.expectRevert(ValuationUpdateNotAllowed.selector);
        vault.updateNewTotalAssets(1);

        uint256 ref = vault.totalAssets();
        propose(ref, ref);
        assertTrue(vault.isTotalAssetsValid());
    }

    function test_propose_onlyValuationManager() public {
        seed(6);
        vm.expectRevert(abi.encodeWithSelector(OnlyValuationManager.selector, vault.valuationManager()));
        vault.proposeTotalAssetsWithReference(1, 1, block.timestamp);
    }

    function test_councilPropose_onlySecurityCouncil() public {
        seed(6);
        vm.expectRevert(abi.encodeWithSelector(OnlySecurityCouncil.selector, vault.securityCouncil()));
        vault.securityCouncilProposeTotalAssetsWithReference(1, 1, block.timestamp);
    }

    function test_propose_revertsWhenPaused() public {
        seed(6);
        vm.prank(vault.owner());
        vault.pause();

        vm.prank(vault.valuationManager());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.proposeTotalAssetsWithReference(1, 1, block.timestamp);

        vm.prank(vault.securityCouncil());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.securityCouncilProposeTotalAssetsWithReference(1, 1, block.timestamp);
    }

    function test_propose_guardrails() public {
        seed(6);
        vm.warp(block.timestamp + 12);
        vm.startPrank(vault.securityCouncil());
        vault.updateActivated(true);
        vault.updateGuardrails(Guardrails({upperRate: ratePerYearToBips(1), lowerRate: negRatePerYearToBips(-2)}));
        vm.stopPrank();

        uint256 ref = vault.totalAssets();
        vm.prank(vault.valuationManager());
        vm.expectRevert(GuardrailsViolation.selector);
        vault.proposeTotalAssetsWithReference(ref, ref * 2, block.timestamp);

        // the same valuation passes without guardrails, through the council
        councilPropose(ref, ref * 2);
        assertProposal(ref, ref * 2);

        // an unchanged valuation is within the guardrails
        propose(ref, ref);
        assertProposal(ref, ref);
    }

    /// @dev The guardrails bound what the settlement would apply, whatever reference is passed.
    function test_propose_guardrailsCannotBeBypassedWithAFakeReference() public {
        seed(6);
        vm.warp(block.timestamp + 12);
        vm.startPrank(vault.securityCouncil());
        vault.updateActivated(true);
        vault.updateGuardrails(Guardrails({upperRate: ratePerYearToBips(1), lowerRate: negRatePerYearToBips(-2)}));
        vm.stopPrank();

        // against a huge reference the valuation barely moves, yet it would double the vault
        uint256 gain = vault.totalAssets();
        vm.prank(vault.valuationManager());
        vm.expectRevert(GuardrailsViolation.selector);
        vault.proposeTotalAssetsWithReference(1e30, 1e30 + gain, block.timestamp);
    }

    /// @dev The valuation manager cannot propose a loss larger than what the vault holds.
    function test_propose_revertsWhenTheLossExceedsTotalAssets() public {
        seedWindow();
        uint256 ref = vault.totalAssets();
        uint256 shares = vault.balanceOf(user1.addr) / 10;
        vm.prank(user1.addr);
        vault.syncRedeem(shares, user1.addr, 0);

        vm.prank(vault.valuationManager());
        vm.expectRevert(LossExceedsTotalAssets.selector);
        vault.proposeTotalAssetsWithReference(ref, 0, block.timestamp);
    }

    function test_propose_replacesThePreviousProposal() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref * 11 / 10);
        propose(ref, ref * 12 / 10);
        assertProposal(ref, ref * 12 / 10);

        vm.prank(vault.safe());
        vm.expectRevert(WrongTotalAssetsProposalWithReference.selector);
        vault.settleWithReference(ref, ref * 11 / 10, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));

        settleProposal(ref, ref * 12 / 10);
        assertEq(vault.totalAssets(), ref * 12 / 10);
    }

    function test_propose_revertsOnReferenceNotAfterTheLastSettlement() public {
        seed(6);
        uint256 lastSettlement = block.timestamp - 1;
        vm.warp(block.timestamp + 100);

        // the second of the settlement is refused too: a measure made just before it cannot be told apart
        vm.prank(vault.valuationManager());
        vm.expectRevert(InvalidReferenceTimestamp.selector);
        vault.proposeTotalAssetsWithReference(1, 1, lastSettlement);

        vm.prank(vault.securityCouncil());
        vm.expectRevert(InvalidReferenceTimestamp.selector);
        vault.securityCouncilProposeTotalAssetsWithReference(1, 1, lastSettlement);

        uint256 ref = vault.totalAssets();
        vm.prank(vault.valuationManager());
        vault.proposeTotalAssetsWithReference(ref, ref, lastSettlement + 1);
        assertProposal(ref, ref);
    }

    function test_propose_revertsOnReferenceInTheFuture() public {
        seed(6);
        vm.prank(vault.valuationManager());
        vm.expectRevert(InvalidReferenceTimestamp.selector);
        vault.proposeTotalAssetsWithReference(1, 1, block.timestamp + 1);
    }

    /// @dev A valuation measured before a settlement cannot be proposed after it.
    function test_propose_revertsWhenASettlementHappenedSinceTheReference() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref * 11 / 10);
        uint256 measuredAt = block.timestamp;
        vm.warp(block.timestamp + 1 days);
        settleProposal(ref, ref * 11 / 10);

        vm.prank(vault.valuationManager());
        vm.expectRevert(InvalidReferenceTimestamp.selector);
        vault.proposeTotalAssetsWithReference(ref, ref * 12 / 10, measuredAt);
    }

    // ******************** settlement ******************** //

    function test_settle_emitsNewTotalAssetsUpdatedThenTotalAssetsUpdated() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        uint256 newTotalAssets = ref * 11 / 10;
        propose(ref, newTotalAssets);
        dealAmountAndApprove(vault.safe(), newTotalAssets);

        vm.prank(vault.safe());
        vm.expectEmit(address(vault));
        emit NewTotalAssetsUpdated(newTotalAssets);
        vm.expectEmit(address(vault));
        emit TotalAssetsUpdated(newTotalAssets);
        vault.settleWithReference(ref, newTotalAssets, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
        assertEq(vault.totalAssets(), newTotalAssets);
    }

    function test_settle_revertsOnWrongProposal() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref);

        vm.prank(vault.safe());
        vm.expectRevert(WrongTotalAssetsProposalWithReference.selector);
        vault.settleWithReference(ref, ref + 1, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));

        // the same valuation against another reference is another proposal
        vm.prank(vault.safe());
        vm.expectRevert(WrongTotalAssetsProposalWithReference.selector);
        vault.settleWithReference(ref - 1, ref, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_settle_revertsWhenNoProposalPending() public {
        seed(6);
        vm.prank(vault.safe());
        vm.expectRevert(TotalAssetsProposalWithReferenceMissing.selector);
        vault.settleWithReference(1, 1, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    /// @dev With no request to settle, the settlement only applies the valuation.
    function test_settle_modeNone_appliesTheValuation() public {
        seedWindow();
        propose(100_000e6, 110_000e6);
        syncDeposit(user2.addr, 10_000e6);

        vm.prank(vault.safe());
        vault.settleWithReference(100_000e6, 110_000e6, SettleMode.None, new DepositPick[](0), new RedeemPick[](0));
        assertEq(vault.totalAssets(), 120_000e6);
    }

    function test_settle_onlySafe() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref);
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.settleWithReference(ref, ref, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_settle_revertsWhenPaused() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref);
        vm.prank(vault.owner());
        vault.pause();

        vm.prank(vault.safe());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.settleWithReference(ref, ref, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    /// @dev Picks go through the referenced flow as through the total assets flow.
    function test_settle_withPick() public {
        seed(6);
        uint256 shares = deposit(vault.maxDeposit(user1.addr), user1.addr);
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(true);
        vm.prank(user1.addr);
        vault.requestRedeem(shares / 2, user1.addr, user1.addr);

        // the proposal freezes the standby request, which makes it pickable
        uint256 ref = vault.totalAssets();
        propose(ref, ref);
        RedeemPick[] memory picks = new RedeemPick[](1);
        picks[0] = RedeemPick(user1.addr, shares / 2);
        dealAmountAndApprove(vault.safe(), ref);
        vm.prank(vault.safe());
        vault.settleWithReference(ref, ref, SettleMode.Redeem, new DepositPick[](0), picks);

        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares / 2, "full pick not claimable");
    }

    // ******************** coexistence with the total assets flow ******************** //

    /// @dev The referenced flow cannot settle a total assets proposal, and the other way round.
    function test_flowsDoNotSettleEachOther() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref);

        // a pending referenced proposal is not a pending total assets value
        vm.prank(vault.safe());
        vm.expectRevert(NewTotalAssetsMissing.selector);
        vault.settle(ref, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
        settleProposal(ref, ref);

        expireTotalAssets();
        updateNewTotalAssets(ref);

        // a pending total assets value is not a pending referenced proposal
        vm.prank(vault.safe());
        vm.expectRevert(TotalAssetsProposalWithReferenceMissing.selector);
        vault.settleWithReference(ref, ref, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
        settle();
    }

    /// @dev The latest proposal wins: a total assets proposal drops a pending referenced one.
    function test_totalAssetsProposal_dropsPendingReferencedProposal() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref * 11 / 10);

        expireTotalAssets();
        uint256 newTotalAssets = ref * 12 / 10;
        updateNewTotalAssets(newTotalAssets);
        assertNoProposal();

        vm.prank(vault.safe());
        vm.expectRevert(TotalAssetsProposalWithReferenceMissing.selector);
        vault.settleWithReference(ref, ref * 11 / 10, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));

        settle();
        assertEq(vault.totalAssets(), newTotalAssets);
    }

    /// @dev The latest proposal wins: a referenced proposal drops a pending total assets value.
    function test_referencedProposal_dropsPendingTotalAssets() public {
        seed(6);
        expireTotalAssets();
        uint256 ref = vault.totalAssets();
        uint256 newTotalAssets = ref * 12 / 10;
        updateNewTotalAssets(newTotalAssets);

        propose(ref, ref * 11 / 10);
        assertEq(vault.newTotalAssets(), NONE, "total assets still pending");

        vm.prank(vault.safe());
        vm.expectRevert(NewTotalAssetsMissing.selector);
        vault.settle(newTotalAssets, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));

        settleProposal(ref, ref * 11 / 10);
        assertEq(vault.totalAssets(), ref * 11 / 10);
    }

    /// @dev The two flows can alternate from one valuation to the next.
    function test_flowsAlternate() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref * 11 / 10);
        settleProposal(ref, ref * 11 / 10);
        assertEq(vault.totalAssets(), ref * 11 / 10);

        expireTotalAssets();
        uint256 newTotalAssets = vault.totalAssets() * 2;
        updateAndSettle(newTotalAssets);
        assertEq(vault.totalAssets(), newTotalAssets);

        vm.warp(block.timestamp + 1);
        ref = vault.totalAssets();
        propose(ref, ref * 9 / 10);
        settleProposal(ref, ref * 9 / 10);
        assertEq(vault.totalAssets(), ref * 9 / 10);
    }

    // ******************** closing ******************** //

    /// @dev initiateClosing proposes the pending valuation again, which freezes the requests made since.
    function test_close_settlesRequestMadeAfterTheProposal() public {
        seed(6);
        uint256 shares = deposit(vault.maxDeposit(user1.addr), user1.addr);
        uint256 ref = vault.totalAssets();
        uint256 newTotalAssets = ref * 11 / 10;
        propose(ref, newTotalAssets);
        requestRedeem(shares / 2, user1.addr);

        vm.expectEmit(address(vault));
        emit TotalAssetsProposedWithReference(ref, newTotalAssets);
        initiateClosing();
        assertProposal(ref, newTotalAssets);

        closeProposal(ref, newTotalAssets);
        assertEq(uint256(vault.state()), uint256(State.Closed));
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares / 2, "request not settled by the closing");
    }

    function test_close_revertsOnWrongOrMissingProposal() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        initiateClosing();

        vm.prank(vault.safe());
        vm.expectRevert(TotalAssetsProposalWithReferenceMissing.selector);
        vault.closeWithReference(ref, ref);

        propose(ref, ref);
        vm.prank(vault.safe());
        vm.expectRevert(WrongTotalAssetsProposalWithReference.selector);
        vault.closeWithReference(ref, ref + 1);

        // a pending referenced proposal is not a pending total assets value
        vm.prank(vault.safe());
        vm.expectRevert(NewTotalAssetsMissing.selector);
        vault.close(ref);
    }

    function test_close_onlySafeAndOnlyClosing() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref);

        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.closeWithReference(ref, ref);

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(NotClosing.selector, State.Open));
        vault.closeWithReference(ref, ref);

        initiateClosing();
        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(NotOpen.selector, State.Closing));
        vault.settleWithReference(ref, ref, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_propose_revertsWhenClosed() public {
        seed(6);
        uint256 ref = vault.totalAssets();
        propose(ref, ref);
        initiateClosing();
        closeProposal(ref, ref);

        vm.prank(vault.valuationManager());
        vm.expectRevert(Closed.selector);
        vault.proposeTotalAssetsWithReference(ref, ref, block.timestamp);

        vm.prank(vault.securityCouncil());
        vm.expectRevert(Closed.selector);
        vault.securityCouncilProposeTotalAssetsWithReference(ref, ref, block.timestamp);
    }

    // ******************** management fee cap ******************** //

    function test_totalLoss_withManagementFee_takesNoFee() public {
        seed(6, 200);
        uint256 ref = vault.totalAssets();
        councilPropose(ref, 0);
        vm.warp(block.timestamp + 1 days);
        settleProposal(ref, 0);
        assertEq(vault.totalAssets(), 0);
        assertEq(vault.balanceOf(vault.feeReceiver()), 0);
    }

    function test_nearTotalLoss_managementFeeCappedAtTotalAssets() public {
        seed(6, 200);
        uint256 ref = vault.totalAssets();
        uint256 remaining = ref / 100_000;
        councilPropose(ref, remaining);
        vm.warp(block.timestamp + 1 days);
        settleProposal(ref, remaining);
        // the fee due exceeds what is left, so the fee receiver ends up with almost all of it
        assertApproxEqRel(vault.convertToAssets(vault.balanceOf(vault.feeReceiver())), remaining, 0.01e18);
    }
}
