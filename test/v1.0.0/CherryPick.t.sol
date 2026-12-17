// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AccessMode, SettleMode, State} from "@src/v1.0.0/primitives/Enums.sol";

contract TestCherryPick is BaseTest {
    uint40 constant STANDBY_REDEEM_ID = type(uint40).max - 1;
    uint256 shares1;
    uint256 shares2;

    function setUp() public {
        enableWhitelist = false;
        setUpVault(0, 0, 0, 0, 100);
        dealAndApprove(user1.addr);
        dealAndApprove(user2.addr);
        requestDeposit(assetBalance(user1.addr), user1.addr);
        requestDeposit(assetBalance(user2.addr), user2.addr);
        updateAndSettle(0);
        deposit(vault.claimableDepositRequest(0, user1.addr), user1.addr);
        deposit(vault.claimableDepositRequest(0, user2.addr), user2.addr);
        shares1 = balance(user1.addr);
        shares2 = balance(user2.addr);
        setMode(true);
    }

    // ## Helpers ## //

    function setMode(
        bool enabled
    ) internal {
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(enabled);
    }

    function standbyRequest(
        address user,
        uint256 shares
    ) internal {
        vm.prank(user);
        assertEq(vault.requestRedeem(shares, user, user), STANDBY_REDEEM_ID);
    }

    function propose() internal {
        updateNewTotalAssets(vault.totalAssets());
        vm.warp(block.timestamp + 1 days);
    }

    function settleWith(
        SettleMode mode,
        RedeemPick[] memory picks
    ) internal {
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 newTotalAssets = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.settle(newTotalAssets, mode, new DepositPick[](0), picks);
    }

    function onePick(
        address controller,
        uint256 shares
    ) internal pure returns (RedeemPick[] memory picks) {
        picks = new RedeemPick[](1);
        picks[0] = RedeemPick(controller, shares);
    }

    function twoPicks(
        address a,
        uint256 sharesA,
        address b,
        uint256 sharesB
    ) internal pure returns (RedeemPick[] memory picks) {
        picks = new RedeemPick[](2);
        (picks[0], picks[1]) =
            a < b ? (RedeemPick(a, sharesA), RedeemPick(b, sharesB)) : (RedeemPick(b, sharesB), RedeemPick(a, sharesA));
    }

    function expectedPayout(
        uint256 shares,
        uint40 epochId
    ) internal view returns (uint256) {
        return vault.convertToAssets(shares - FeeLib.computeFee(shares, uint16(vault.exitRate())), epochId);
    }

    // ## Mode ## //

    function test_setRedeemCherryPickMode_onlySafe() public {
        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.setRedeemCherryPickMode(false);
    }

    function test_setRedeemCherryPickMode_emits() public {
        vm.expectEmit(address(vault));
        emit RedeemCherryPickModeUpdated(false);
        setMode(false);
    }

    function test_initiateClosing_switchesModeOffAndForbidsSwitchingOn() public {
        vm.expectEmit(address(vault));
        emit RedeemCherryPickModeUpdated(false);
        vm.prank(vault.owner());
        vault.initiateClosing();

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(NotOpen.selector, State.Closing));
        vault.setRedeemCherryPickMode(true);
    }

    // ## Request ## //

    function test_requestRedeem_goesToStandby() public {
        standbyRequest(user1.addr, shares1 / 2);
        standbyRequest(user1.addr, shares1 / 4);

        assertEq(vault.pendingRedeemRequest(STANDBY_REDEEM_ID, user1.addr), shares1 / 2 + shares1 / 4);
        assertEq(vault.pendingRedeemRequest(0, user1.addr), shares1 / 2 + shares1 / 4);
        assertEq(vault.lastRedeemRequestId(user1.addr), STANDBY_REDEEM_ID);
    }

    function test_requestRedeem_standbyEmitsEpochAndPoolSize() public {
        uint40 epochId = vault.redeemEpochId();
        vm.expectEmit(address(vault));
        emit StandbyRedeemRequest(user1.addr, epochId, shares1 / 2, shares1 / 2);
        standbyRequest(user1.addr, shares1 / 2);

        vm.expectEmit(address(vault));
        emit StandbyRedeemRequest(user2.addr, epochId, shares2 / 4, shares1 / 2 + shares2 / 4);
        standbyRequest(user2.addr, shares2 / 4);

        // the next proposal freezes them; a request after it joins the next epoch
        propose();
        vm.prank(user1.addr);
        vault.transfer(user3.addr, shares1 / 4);
        vm.expectEmit(address(vault));
        emit StandbyRedeemRequest(user3.addr, epochId + 2, shares1 / 4, shares1 / 2 + shares2 / 4 + shares1 / 4);
        standbyRequest(user3.addr, shares1 / 4);
    }

    function test_requestRedeem_frozenStandbyBlocksNewRequest() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();

        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestRedeem(1, user1.addr, user1.addr);

        // also blocked with the mode off
        setMode(false);
        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestRedeem(1, user1.addr, user1.addr);
    }

    function test_requestRedeem_standbyBlocksRegularRequest() public {
        standbyRequest(user1.addr, shares1 / 2);
        setMode(false);

        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestRedeem(1, user1.addr, user1.addr);
    }

    function test_requestRedeem_regularPendingBlocksStandby() public {
        setMode(false);
        requestRedeem(shares1 / 2, user1.addr);
        setMode(true);

        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestRedeem(1, user1.addr, user1.addr);
    }

    function test_requestRedeem_needsControllerConsent() public {
        vm.prank(user1.addr);
        vault.approve(user2.addr, shares1);

        // allowance-only caller
        vm.prank(user2.addr);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.requestRedeem(shares1, user1.addr, user1.addr);

        // planting a request on someone else
        vm.prank(user2.addr);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.requestRedeem(1, user1.addr, user2.addr);
    }

    function test_requestRedeem_autoClaimsRegularBeforeStandby() public {
        setMode(false);
        requestRedeem(shares1 / 2, user1.addr);
        propose();
        settle();
        setMode(true);

        uint256 assetsBefore = assetBalance(user1.addr);
        standbyRequest(user1.addr, shares1 / 4);

        assertGt(assetBalance(user1.addr), assetsBefore, "claimable not auto-claimed");
        assertEq(vault.pendingRedeemRequest(0, user1.addr), shares1 / 4);
    }

    // ## Valuation ## //

    function test_proposal_excludesStandbyFromRegularBatch() public {
        standbyRequest(user1.addr, shares1 / 2);
        setMode(false);
        requestRedeem(shares2 / 2, user2.addr);

        propose();
        settle();

        assertEq(vault.claimableRedeemRequest(0, user2.addr), shares2 / 2);
        assertEq(vault.pendingRedeemRequest(0, user1.addr), shares1 / 2);
        assertEq(IERC20(address(vault)).balanceOf(vault.pendingSilo()), shares1 / 2);
    }

    function test_proposal_freezesEpochWithStandbyOnly() public {
        standbyRequest(user1.addr, shares1 / 2);
        uint40 epochId = vault.redeemEpochId();
        propose();
        assertEq(vault.redeemEpochId(), epochId + 2);
    }

    function test_proposal_modeOnEmptySiloFreezesNothing() public {
        uint40 epochId = vault.redeemEpochId();
        propose();
        assertEq(vault.redeemEpochId(), epochId);
    }

    // ## Settle ## //

    function test_settleBoth_modeOnNothingPending() public {
        propose();
        settleWith(SettleMode.Both, new RedeemPick[](0));
    }

    function test_settleNone_appliesValuationOnly() public {
        propose();
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.None, new DepositPick[](0), new RedeemPick[](0));
        assertEq(vault.totalAssets(), nta);
    }

    /// @dev Mode off at valuation P1, switched on, then a request: not pickable at P1's settle, pickable at P2's.
    function _requestAfterModeOffValuation(
        bool regularPendingAtP1
    ) internal {
        setMode(false);
        if (regularPendingAtP1) requestRedeem(shares2 / 2, user2.addr);
        propose();
        setMode(true);
        standbyRequest(user1.addr, shares1 / 2);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        // P1 froze nothing when the silo was empty, so the frozen epoch check fires before the per-pick one
        vm.prank(vault.safe());
        vm.expectRevert(
            regularPendingAtP1
                ? abi.encodeWithSelector(PickNotFrozen.selector, user1.addr)
                : abi.encodeWithSelector(NoFrozenEpoch.selector)
        );
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 2));
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), new RedeemPick[](0));
        assertEq(vault.pendingRedeemRequest(0, user1.addr), shares1 / 2);

        propose();
        settleWith(SettleMode.Redeem, onePick(user1.addr, shares1 / 2));
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
    }

    function test_pick_requestAfterModeOffValuation_emptySilo() public {
        _requestAfterModeOffValuation(false);
    }

    function test_pick_requestAfterModeOffValuation_regularBatch() public {
        _requestAfterModeOffValuation(true);
    }

    function test_settle_revertsWhenSafeCannotFund() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        uint256 nta = vault.newTotalAssets();
        dealAmountAndApprove(vault.safe(), 0);

        vm.startPrank(vault.safe());
        vm.expectRevert(InsufficientSafeAssets.selector);
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 2));

        // the regular batch is not skipped silently either
        vm.stopPrank();
        setMode(false);
        requestRedeem(shares2 / 2, user2.addr);
        propose();
        nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vm.expectRevert(InsufficientSafeAssets.selector);
        vault.settle(nta, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    // ## Pick ## //

    function test_fullPick_becomesClaimable() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        uint40 epochId = vault.redeemEpochId() - 2;
        uint256 assetsBefore = assetBalance(user1.addr);

        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vm.expectEmit(address(vault));
        emit RedeemRequestPicked(user1.addr, epochId, shares1 / 2, 0);
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 2));

        assertEq(assetBalance(user1.addr), assetsBefore, "full pick must not transfer");
        assertEq(vault.lastRedeemRequestId(user1.addr), epochId);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
        assertEq(vault.claimableRedeemRequest(STANDBY_REDEEM_ID, user1.addr), 0);

        uint256 expected = expectedPayout(shares1 / 2, epochId);
        assertEq(redeem(shares1 / 2, user1.addr), expected);
    }

    function test_partialPick_paysAtSnapshotPrice() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        uint40 epochId = vault.redeemEpochId() - 2;
        uint256 assetsBefore = assetBalance(user1.addr);

        settleWith(SettleMode.Redeem, onePick(user1.addr, shares1 / 4));

        assertEq(assetBalance(user1.addr) - assetsBefore, expectedPayout(shares1 / 4, epochId));
        assertEq(vault.lastRedeemRequestId(user1.addr), STANDBY_REDEEM_ID);
        assertEq(vault.pendingRedeemRequest(0, user1.addr), shares1 / 2 - shares1 / 4);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), 0);

        // the remainder stays frozen
        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestRedeem(1, user1.addr, user1.addr);

        // and is picked in full at the next settlement
        propose();
        settleWith(SettleMode.Redeem, onePick(user1.addr, shares1 / 2 - shares1 / 4));
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2 - shares1 / 4);
    }

    function test_pickEvents_emittedBeforeSettleRedeem() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        uint40 epochId = vault.redeemEpochId() - 2;
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        vm.recordLogs();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 4));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 picked = type(uint256).max;
        uint256 pool = type(uint256).max;
        uint256 settled = type(uint256).max;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == RedeemRequestPicked.selector) {
                picked = i;
                assertEq(logs[i].topics[2], bytes32(uint256(epochId)));
                (uint256 shares, uint256 remaining) = abi.decode(logs[i].data, (uint256, uint256));
                assertEq(shares, shares1 / 4);
                assertEq(remaining, shares1 / 2 - shares1 / 4);
            }
            if (logs[i].topics[0] == StandbySharesPicked.selector) {
                pool = i;
                assertEq(logs[i].topics[1], bytes32(uint256(epochId)));
                (uint256 total, uint256 left) = abi.decode(logs[i].data, (uint256, uint256));
                assertEq(total, shares1 / 4);
                assertEq(left, shares1 / 2 - shares1 / 4);
            }
            if (logs[i].topics[0] == SettleRedeem.selector) settled = i;
        }
        assertLt(picked, pool, "RedeemRequestPicked must precede StandbySharesPicked");
        assertLt(pool, settled, "StandbySharesPicked must precede SettleRedeem");
        assertLt(settled, logs.length);
    }

    function test_partialPick_zeroAssetsSkipsTransfer() public {
        standbyRequest(user1.addr, shares1 / 2);
        standbyRequest(user2.addr, shares2 / 2);
        propose();
        uint40 epochId = vault.redeemEpochId() - 2;
        assertEq(expectedPayout(1, epochId), 0, "1 share must be worth 0 assets for this test");
        uint256 assetsBefore = assetBalance(user1.addr);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        vm.recordLogs();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), twoPicks(user1.addr, 1, user2.addr, shares2 / 2));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        for (uint256 i; i < logs.length; i++) {
            bool assetTransferToUser1 = logs[i].emitter == vault.asset()
                && logs[i].topics[0] == IERC20.Transfer.selector
                && logs[i].topics[2] == bytes32(uint256(uint160(user1.addr)));
            assertFalse(assetTransferToUser1, "no zero transfer");
        }
        assertEq(assetBalance(user1.addr), assetsBefore);
        assertEq(vault.pendingRedeemRequest(0, user1.addr), shares1 / 2 - 1);
    }

    function test_picks_withRegularBatch() public {
        standbyRequest(user1.addr, shares1 / 2);
        standbyRequest(user2.addr, shares2 / 2);
        propose();
        uint256 assetsBefore = assetBalance(user2.addr);

        settleWith(SettleMode.Both, twoPicks(user1.addr, shares1 / 2, user2.addr, shares2 / 4));

        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
        assertGt(assetBalance(user2.addr), assetsBefore);
        assertEq(vault.pendingRedeemRequest(0, user2.addr), shares2 / 2 - shares2 / 4);
        assertEq(IERC20(address(vault)).balanceOf(vault.pendingSilo()), shares2 / 2 - shares2 / 4);
    }

    function test_pick_reverts() public {
        standbyRequest(user1.addr, shares1 / 2);
        standbyRequest(user2.addr, shares2 / 2);
        propose();
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        RedeemPick[] memory unsorted = twoPicks(user1.addr, 1, user2.addr, 1);
        (unsorted[0], unsorted[1]) = (unsorted[1], unsorted[0]);
        vm.startPrank(vault.safe());
        vm.expectRevert(PicksNotSorted.selector);
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), unsorted);

        vm.expectRevert(PicksNotSorted.selector);
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), twoPicks(user1.addr, 1, user1.addr, 1));

        vm.expectRevert(abi.encodeWithSelector(ZeroPick.selector, user1.addr));
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, 0));

        vm.expectRevert(abi.encodeWithSelector(PickExceedsStandby.selector, user1.addr, shares1 / 2 + 1, shares1 / 2));
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 2 + 1));

        vm.expectRevert(abi.encodeWithSelector(PickNotFrozen.selector, user3.addr));
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user3.addr, 1));

        vm.expectRevert(PicksNotAllowed.selector);
        vault.settle(nta, SettleMode.Deposit, new DepositPick[](0), onePick(user1.addr, 1));

        vm.expectRevert(PicksNotAllowed.selector);
        vault.settle(nta, SettleMode.None, new DepositPick[](0), onePick(user1.addr, 1));
        vm.stopPrank();
    }

    function test_pick_revertsOnUnfrozenRequest() public {
        // user2's request makes the proposal freeze an epoch; user1's comes after it
        standbyRequest(user2.addr, shares2 / 2);
        propose();
        standbyRequest(user1.addr, shares1 / 2);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(PickNotFrozen.selector, user1.addr));
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, 1));
    }

    function test_partialPick_revertsForBlacklistedController() public {
        vm.prank(vault.owner());
        vault.switchAccessMode(AccessMode.Blacklist);
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        blacklist(user1.addr);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, user1.addr));
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 4));

        // a full pick still goes through
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), onePick(user1.addr, shares1 / 2));
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
    }

    function test_pick_afterModeOff() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        setMode(false);

        settleWith(SettleMode.Redeem, onePick(user1.addr, shares1 / 2));

        assertEq(vault.pendingRedeemRequest(STANDBY_REDEEM_ID, user1.addr), 0);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
    }

    function test_pick_joinsLatestFrozenEpoch() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        uint256 firstEpochId = vault.redeemEpochId() - 2;
        settleWith(SettleMode.Deposit, new RedeemPick[](0));
        // the redeem batch was not settled, so the next proposal freezes a newer epoch
        propose();
        uint40 epochId = uint40(vault.redeemEpochId() - 2);
        assertGt(epochId, firstEpochId);

        settleWith(SettleMode.Redeem, onePick(user1.addr, shares1 / 2));

        assertEq(vault.lastRedeemRequestId(user1.addr), epochId);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
    }

    function test_settleBoth_depositFundsPickedRedeem() public {
        standbyRequest(user1.addr, shares1 / 2);
        dealAndApprove(user2.addr);
        requestDeposit(assetBalance(user2.addr), user2.addr);
        propose();
        // the safe holds nothing: only the deposit settled first can fund the redeem
        dealAmountAndApprove(vault.safe(), 0);
        uint256 nta = vault.newTotalAssets();

        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Both, new DepositPick[](0), onePick(user1.addr, shares1 / 2));

        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
    }

    function test_claim_revertsOnStandbyWhileOpen() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        settleWith(SettleMode.Redeem, new RedeemPick[](0));

        vm.startPrank(user1.addr);
        vm.expectRevert(RequestIdNotClaimable.selector);
        vault.redeem(shares1 / 2, user1.addr, user1.addr);
        vm.expectRevert(RequestIdNotClaimable.selector);
        vault.withdraw(1, user1.addr, user1.addr);
        vm.stopPrank();
    }

    // ## Closing ## //

    function test_close_settlesStandbyPool() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();
        settleWith(SettleMode.Redeem, onePick(user1.addr, shares1 / 4));
        standbyRequest(user2.addr, shares2 / 2);

        vm.prank(vault.owner());
        vault.initiateClosing();
        updateNewTotalAssets(vault.totalAssets());
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets() * 2);
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.close(nta);

        assertEq(IERC20(address(vault)).balanceOf(vault.pendingSilo()), 0);
        assertEq(vault.pendingRedeemRequest(0, user2.addr), 0);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2 - shares1 / 4);
        assertEq(vault.claimableRedeemRequest(0, user2.addr), shares2 / 2);
        assertEq(vault.maxRedeem(user2.addr), shares2 / 2);

        uint256 expected = expectedPayout(shares2 / 2, STANDBY_REDEEM_ID);
        assertGt(expected, 0);
        assertEq(redeem(shares2 / 2, user2.addr), expected);
        redeem(shares1 / 2 - shares1 / 4, user1.addr);
    }

    /// @dev A batch worth 0 assets settles with its picks, so the redeem epoch still moves forward.
    function test_settle_zeroAssetBatchSettlesPicks() public {
        standbyRequest(user1.addr, shares1 / 2);
        updateNewTotalAssets(0);
        vm.warp(block.timestamp + 1 days);
        RedeemPick[] memory picks = new RedeemPick[](1);
        picks[0] = RedeemPick(user1.addr, shares1 / 2);
        settleWith(SettleMode.Redeem, picks);

        assertEq(vault.pendingRedeemRequest(STANDBY_REDEEM_ID, user1.addr), 0);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
        assertEq(redeem(shares1 / 2, user1.addr), 0);
    }

    /// @dev A final batch worth 0 assets still settles, so the standby request doesn't stay stuck pending.
    function test_close_zeroAssetBatchSettlesStandby() public {
        standbyRequest(user1.addr, shares1 / 2);
        vm.prank(vault.owner());
        vault.initiateClosing();
        updateNewTotalAssets(0);
        dealAmountAndApprove(vault.safe(), 0);
        vm.prank(vault.safe());
        vault.close(0);

        assertEq(vault.pendingRedeemRequest(0, user1.addr), 0);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares1 / 2);
        assertEq(redeem(shares1 / 2, user1.addr), 0);
    }

    // ## Cancel ## //

    function test_cancel_beforeProposal() public {
        standbyRequest(user1.addr, shares1 / 2);

        vm.prank(user1.addr);
        vault.cancelRequestRedeem(user1.addr);

        assertEq(balance(user1.addr), shares1);
        assertEq(vault.pendingRedeemRequest(STANDBY_REDEEM_ID, user1.addr), 0);

        // a new standby request after a cancel is not frozen by the stale stamp
        propose();
        standbyRequest(user1.addr, 1);
    }

    function test_cancel_frozenOnlyBySuperOperator() public {
        standbyRequest(user1.addr, shares1 / 2);
        propose();

        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(RequestNotCancelable.selector, STANDBY_REDEEM_ID));
        vault.cancelRequestRedeem(user1.addr);

        vm.prank(superOperator.addr);
        vault.cancelRequestRedeem(user1.addr);
        assertEq(balance(user1.addr), shares1);
    }

    function test_cancel_revertsOnceSettledByClose() public {
        standbyRequest(user1.addr, shares1 / 2);
        vm.prank(vault.owner());
        vault.initiateClosing();
        updateNewTotalAssets(vault.totalAssets());
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.close(nta);

        vm.prank(superOperator.addr);
        vm.expectRevert(abi.encodeWithSelector(RequestNotCancelable.selector, STANDBY_REDEEM_ID));
        vault.cancelRequestRedeem(user1.addr);
    }
}
