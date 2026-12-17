// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {SettleMode, State} from "@src/v1.0.0/primitives/Enums.sol";

contract TestCherryPickDeposit is BaseTest {
    uint40 constant STANDBY_REDEEM_ID = type(uint40).max;
    // account 0 of the sub-account test prefix: 0xbeef followed by zeros
    uint160 constant PREFIX = uint160(0xBEEF) << 144;
    uint256 amount;
    uint256 shares3;

    function setUp() public {
        enableWhitelist = false;
        setUpVault(0, 0, 0, 100, 0);
        amount = 1000 * 10 ** vault.underlyingDecimals();
        dealAndApprove(user1.addr);
        dealAndApprove(user2.addr);
        dealAndApprove(user3.addr);
        // a first holder, so picks settle against a non-empty vault
        requestDeposit(amount, user3.addr);
        updateAndSettle(0);
        shares3 = deposit(amount, user3.addr);
        setMode(true);
    }

    // ## Helpers ## //

    function setMode(
        bool enabled
    ) internal {
        vm.prank(vault.safe());
        vault.setDepositCherryPickMode(enabled);
    }

    function standbyRequest(
        address user,
        uint256 assets
    ) internal {
        vm.prank(user);
        assertEq(vault.requestDeposit(assets, user, user), STANDBY_REDEEM_ID);
    }

    function propose() internal {
        updateNewTotalAssets(vault.totalAssets());
        vm.warp(block.timestamp + 1 days);
    }

    function settleWith(
        SettleMode mode,
        DepositPick[] memory picks
    ) internal {
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 newTotalAssets = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.settle(newTotalAssets, mode, picks, new RedeemPick[](0));
    }

    function closeVault() internal {
        vm.prank(vault.owner());
        vault.initiateClosing();
        updateNewTotalAssets(vault.totalAssets());
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.close(nta);
    }

    function onePick(
        address controller,
        uint256 assets
    ) internal pure returns (DepositPick[] memory picks) {
        picks = new DepositPick[](1);
        picks[0] = DepositPick(controller, assets);
    }

    function twoPicks(
        address a,
        uint256 assetsA,
        address b,
        uint256 assetsB
    ) internal pure returns (DepositPick[] memory picks) {
        picks = new DepositPick[](2);
        (picks[0], picks[1]) = a < b
            ? (DepositPick(a, assetsA), DepositPick(b, assetsB))
            : (DepositPick(b, assetsB), DepositPick(a, assetsA));
    }

    function expectedShares(
        uint256 assets,
        uint40 epochId
    ) internal view returns (uint256 shares) {
        shares = vault.convertToShares(assets, epochId);
        shares -= FeeLib.computeFee(shares, vault.getSettlementEntryFeeRate(epochId));
    }

    function siloAssets() internal view returns (uint256) {
        return assetBalance(vault.pendingSilo());
    }

    // ## Mode ## //

    function test_setDepositCherryPickMode_onlySafe() public {
        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.setDepositCherryPickMode(false);
    }

    function test_setDepositCherryPickMode_emits() public {
        vm.expectEmit(address(vault));
        emit DepositCherryPickModeUpdated(false);
        setMode(false);
    }

    function test_initiateClosing_switchesDepositModeOffAndForbidsSwitchingOn() public {
        vm.expectEmit(address(vault));
        emit DepositCherryPickModeUpdated(false);
        vm.prank(vault.owner());
        vault.initiateClosing();

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(NotOpen.selector, State.Closing));
        vault.setDepositCherryPickMode(true);
    }

    function test_modes_areIndependent() public {
        // deposit mode on: a redeem request stays regular
        assertEq(requestRedeem(shares3 / 2, user3.addr), vault.redeemEpochId());

        // redeem mode on, deposit mode off: a deposit request stays regular
        setMode(false);
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(true);
        assertEq(requestDeposit(amount, user1.addr), vault.depositEpochId());
        assertEq(vault.standbyAssets(), 0);
    }

    // ## Request ## //

    function test_requestDeposit_goesToStandby() public {
        standbyRequest(user1.addr, amount / 2);
        standbyRequest(user1.addr, amount / 4);

        assertEq(vault.pendingDepositRequest(STANDBY_REDEEM_ID, user1.addr), amount / 2 + amount / 4);
        assertEq(vault.pendingDepositRequest(0, user1.addr), amount / 2 + amount / 4);
        assertEq(vault.lastDepositRequestId(user1.addr), STANDBY_REDEEM_ID);
        assertEq(vault.standbyAssets(), amount / 2 + amount / 4);
        assertEq(siloAssets(), amount / 2 + amount / 4);
    }

    function test_requestDeposit_standbyEmitsEpochAndPoolSize() public {
        uint40 epochId = vault.depositEpochId();
        vm.expectEmit(address(vault));
        emit StandbyDepositRequest(user1.addr, epochId, amount / 2, amount / 2);
        standbyRequest(user1.addr, amount / 2);

        vm.expectEmit(address(vault));
        emit StandbyDepositRequest(user2.addr, epochId, amount / 4, amount / 2 + amount / 4);
        standbyRequest(user2.addr, amount / 4);

        // the next proposal freezes them; a request after it joins the next epoch
        propose();
        vm.expectEmit(address(vault));
        emit StandbyDepositRequest(user3.addr, epochId + 2, amount, amount / 2 + amount / 4 + amount);
        standbyRequest(user3.addr, amount);
    }

    function test_requestDeposit_frozenStandbyBlocksNewRequest() public {
        standbyRequest(user1.addr, amount);
        propose();

        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestDeposit(1, user1.addr, user1.addr);

        // also blocked with the mode off
        setMode(false);
        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestDeposit(1, user1.addr, user1.addr);
    }

    /// @dev A top-up in the controller's name cannot refresh a frozen request to make the Safe's pick revert.
    function test_requestDeposit_onBehalfCannotUnfreeze() public {
        standbyRequest(user1.addr, amount);
        propose();

        vm.prank(user2.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestDeposit(1, user1.addr, user2.addr);

        settleWith(SettleMode.Deposit, onePick(user1.addr, amount));
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
    }

    function test_requestDeposit_onBehalfOfPickedControllerNeedsManualClaim() public {
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount));

        vm.prank(user2.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, user1.addr));
        vault.requestDeposit(1, user1.addr, user2.addr);
    }

    function test_requestDeposit_standbyBlocksRegularRequest() public {
        standbyRequest(user1.addr, amount);
        setMode(false);

        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestDeposit(1, user1.addr, user1.addr);
    }

    function test_requestDeposit_regularPendingBlocksStandby() public {
        setMode(false);
        requestDeposit(amount, user1.addr);
        setMode(true);

        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestDeposit(1, user1.addr, user1.addr);
    }

    function test_requestDeposit_onBehalfOpensStandby() public {
        uint256 assetsBefore = assetBalance(user1.addr);

        vm.prank(user2.addr);
        assertEq(vault.requestDeposit(amount, user1.addr, user2.addr), STANDBY_REDEEM_ID);
        assertEq(vault.pendingDepositRequest(0, user1.addr), amount);

        // until the freeze, the controller can cancel it and keep the assets
        vm.prank(user1.addr);
        vault.cancelRequestDeposit();
        assertEq(assetBalance(user1.addr), assetsBefore + amount);
    }

    function test_requestDeposit_autoClaimsRegularBeforeStandby() public {
        setMode(false);
        requestDeposit(amount, user1.addr);
        propose();
        settle();
        setMode(true);

        standbyRequest(user1.addr, amount / 4);

        assertGt(balance(user1.addr), 0, "claimable not auto-claimed");
        assertEq(vault.pendingDepositRequest(0, user1.addr), amount / 4);
    }

    function test_requestDeposit_standbyCountsAgainstMaxCap() public {
        uint256 cap = vault.totalAssets() + amount;
        vm.prank(vault.safe());
        vault.updateMaxCap(cap);
        standbyRequest(user1.addr, amount);

        vm.prank(user2.addr);
        vm.expectRevert(MaxCapReached.selector);
        vault.requestDeposit(1, user2.addr, user2.addr);
    }

    function test_requestDeposit_standbyBelowMinDepositReverts() public {
        vm.prank(vault.safe());
        vault.updateMinDeposit(amount);

        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.requestDeposit(amount - 1, user1.addr, user1.addr);

        standbyRequest(user1.addr, amount);
    }

    // ## Valuation ## //

    function test_proposal_excludesStandbyFromRegularBatch() public {
        standbyRequest(user1.addr, amount);
        setMode(false);
        requestDeposit(amount / 2, user2.addr);

        propose();
        settle();

        assertEq(vault.claimableDepositRequest(0, user2.addr), amount / 2);
        assertEq(vault.pendingDepositRequest(0, user1.addr), amount);
        assertEq(siloAssets(), amount);
    }

    function test_proposal_freezesEpochWithStandbyOnly() public {
        standbyRequest(user1.addr, amount);
        uint40 epochId = vault.depositEpochId();
        propose();
        assertEq(vault.depositEpochId(), epochId + 2);
    }

    function test_proposal_modeOnEmptySiloFreezesNothing() public {
        uint40 epochId = vault.depositEpochId();
        propose();
        assertEq(vault.depositEpochId(), epochId);
    }

    // ## Settle ## //

    function test_settle_depositPicksRefusedWithRedeemOrNone() public {
        standbyRequest(user1.addr, amount);
        propose();
        uint256 nta = vault.newTotalAssets();

        vm.startPrank(vault.safe());
        vm.expectRevert(PicksNotAllowed.selector);
        vault.settle(nta, SettleMode.Redeem, onePick(user1.addr, 1), new RedeemPick[](0));

        vm.expectRevert(PicksNotAllowed.selector);
        vault.settle(nta, SettleMode.None, onePick(user1.addr, 1), new RedeemPick[](0));
        vm.stopPrank();
    }

    function test_settleBoth_modeOnNothingPending() public {
        propose();
        settleWith(SettleMode.Both, new DepositPick[](0));
    }

    function test_settleBoth_depositAndRedeemPicksTogether() public {
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(true);
        standbyRequest(user1.addr, amount);
        vm.prank(user3.addr);
        vault.requestRedeem(shares3 / 2, user3.addr, user3.addr);
        propose();

        RedeemPick[] memory redeemPicks = new RedeemPick[](1);
        redeemPicks[0] = RedeemPick(user3.addr, shares3 / 2);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Both, onePick(user1.addr, amount), redeemPicks);

        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
        assertEq(vault.claimableRedeemRequest(0, user3.addr), shares3 / 2);
    }

    /// @dev Mode off at valuation P1, switched on, then a request: not pickable at P1's settle, pickable at P2's.
    function _requestAfterModeOffValuation(
        bool regularPendingAtP1
    ) internal {
        setMode(false);
        if (regularPendingAtP1) requestDeposit(amount / 2, user2.addr);
        propose();
        setMode(true);
        standbyRequest(user1.addr, amount);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        // P1 froze nothing when the silo was empty, so the frozen epoch check fires before the per-pick one
        vm.prank(vault.safe());
        vm.expectRevert(
            regularPendingAtP1
                ? abi.encodeWithSelector(PickNotFrozen.selector, user1.addr)
                : abi.encodeWithSelector(NoFrozenEpoch.selector)
        );
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount), new RedeemPick[](0));
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Deposit, new DepositPick[](0), new RedeemPick[](0));
        assertEq(vault.pendingDepositRequest(0, user1.addr), amount);

        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount));
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
    }

    function test_pick_requestAfterModeOffValuation_emptySilo() public {
        _requestAfterModeOffValuation(false);
    }

    function test_pick_requestAfterModeOffValuation_regularBatch() public {
        _requestAfterModeOffValuation(true);
    }

    // ## Pick ## //

    function test_fullPick_becomesClaimable() public {
        standbyRequest(user1.addr, amount);
        propose();
        uint40 epochId = vault.depositEpochId() - 2;

        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vm.expectEmit(address(vault));
        emit DepositRequestPicked(user1.addr, epochId, amount, 0);
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount), new RedeemPick[](0));

        assertEq(balance(user1.addr), 0, "full pick must not transfer");
        assertEq(vault.lastDepositRequestId(user1.addr), epochId);
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
        assertEq(vault.claimableDepositRequest(STANDBY_REDEEM_ID, user1.addr), 0);
        assertEq(vault.standbyAssets(), 0);

        uint256 expected = expectedShares(amount, epochId);
        assertEq(deposit(amount, user1.addr), expected);
    }

    function test_partialPick_sendsSharesAtSnapshotPriceAndEntryFee() public {
        standbyRequest(user1.addr, amount);
        propose();
        uint40 epochId = vault.depositEpochId() - 2;

        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.recordLogs();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount / 4), new RedeemPick[](0));

        uint256 expected = expectedShares(amount / 4, epochId);
        assertLt(expected, vault.convertToShares(amount / 4, epochId), "entry fee not taken");
        assertEq(balance(user1.addr), expected);
        assertEq(vault.lastDepositRequestId(user1.addr), STANDBY_REDEEM_ID);
        assertEq(vault.pendingDepositRequest(0, user1.addr), amount - amount / 4);
        assertEq(vault.claimableDepositRequest(0, user1.addr), 0);
        assertEq(vault.standbyAssets(), amount - amount / 4);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool claimed;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] != IERC4626.Deposit.selector) continue;
            claimed = true;
            assertEq(logs[i].topics[1], bytes32(uint256(uint160(user1.addr))));
            assertEq(logs[i].topics[2], bytes32(uint256(uint160(user1.addr))));
            assertEq(logs[i].data, abi.encode(amount / 4, expected));
        }
        assertTrue(claimed, "Deposit not emitted");
    }

    function test_partialPick_remainderPickedLater() public {
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount / 4));

        // the remainder stays frozen
        vm.prank(user1.addr);
        vm.expectRevert(OnlyOneRequestAllowed.selector);
        vault.requestDeposit(1, user1.addr, user1.addr);

        // and is picked in full at the next settlement
        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount - amount / 4));
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount - amount / 4);
        assertEq(siloAssets(), 0);
    }

    function test_pickEvents_emittedBeforeSettleDeposit() public {
        standbyRequest(user1.addr, amount);
        propose();
        uint40 epochId = vault.depositEpochId() - 2;
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        vm.recordLogs();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount / 4), new RedeemPick[](0));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        uint256 picked = type(uint256).max;
        uint256 pool = type(uint256).max;
        uint256 settled = type(uint256).max;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].topics[0] == DepositRequestPicked.selector) {
                picked = i;
                assertEq(logs[i].topics[2], bytes32(uint256(epochId)));
                assertEq(logs[i].data, abi.encode(amount / 4, amount - amount / 4));
            }
            if (logs[i].topics[0] == StandbyAssetsPicked.selector) {
                pool = i;
                assertEq(logs[i].topics[1], bytes32(uint256(epochId)));
                assertEq(logs[i].data, abi.encode(amount / 4, amount - amount / 4));
            }
            if (logs[i].topics[0] == SettleDeposit.selector) settled = i;
        }
        assertLt(picked, pool, "DepositRequestPicked must precede StandbyAssetsPicked");
        assertLt(pool, settled, "StandbyAssetsPicked must precede SettleDeposit");
        assertLt(settled, logs.length);
    }

    function test_picks_withRegularBatch() public {
        setMode(false);
        requestDeposit(amount / 2, user3.addr);
        setMode(true);
        standbyRequest(user1.addr, amount);
        standbyRequest(user2.addr, amount);
        propose();

        settleWith(SettleMode.Both, twoPicks(user1.addr, amount, user2.addr, amount / 4));

        assertEq(vault.claimableDepositRequest(0, user3.addr), amount / 2);
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
        assertGt(balance(user2.addr), 0);
        assertEq(vault.pendingDepositRequest(0, user2.addr), amount - amount / 4);
        assertEq(siloAssets(), amount - amount / 4);
    }

    function test_pick_reverts() public {
        standbyRequest(user1.addr, amount);
        standbyRequest(user2.addr, amount);
        propose();
        uint256 nta = vault.newTotalAssets();
        RedeemPick[] memory none = new RedeemPick[](0);

        DepositPick[] memory unsorted = twoPicks(user1.addr, 1, user2.addr, 1);
        (unsorted[0], unsorted[1]) = (unsorted[1], unsorted[0]);
        vm.startPrank(vault.safe());
        vm.expectRevert(PicksNotSorted.selector);
        vault.settle(nta, SettleMode.Deposit, unsorted, none);

        vm.expectRevert(PicksNotSorted.selector);
        vault.settle(nta, SettleMode.Deposit, twoPicks(user1.addr, 1, user1.addr, 1), none);

        vm.expectRevert(abi.encodeWithSelector(ZeroPick.selector, user1.addr));
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, 0), none);

        vm.expectRevert(abi.encodeWithSelector(PickExceedsStandby.selector, user1.addr, amount + 1, amount));
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount + 1), none);

        vm.expectRevert(abi.encodeWithSelector(PickNotFrozen.selector, user3.addr));
        vault.settle(nta, SettleMode.Deposit, onePick(user3.addr, 1), none);
        vm.stopPrank();
    }

    function test_pick_revertsOnUnfrozenRequest() public {
        // user2's request makes the proposal freeze an epoch; user1's comes after it
        standbyRequest(user2.addr, amount);
        propose();
        standbyRequest(user1.addr, amount);
        uint256 nta = vault.newTotalAssets();

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(PickNotFrozen.selector, user1.addr));
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, 1), new RedeemPick[](0));
    }

    function test_partialPick_revertsForBlacklistedController() public {
        standbyRequest(user1.addr, amount);
        propose();
        blacklist(user1.addr);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, user1.addr));
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount / 4), new RedeemPick[](0));

        // a full pick still goes through
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Deposit, onePick(user1.addr, amount), new RedeemPick[](0));
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
    }

    function test_partialPick_subAccountSharesGoToPrefixOwner() public {
        address subOwner = address(PREFIX | 1);
        address sub = address(PREFIX | 2);
        dealAmountAndApprove(subOwner, amount);
        vm.prank(subOwner);
        vault.requestDeposit(amount, sub, subOwner);
        propose();
        uint40 epochId = vault.depositEpochId() - 2;

        settleWith(SettleMode.Deposit, onePick(sub, amount / 4));

        assertEq(balance(subOwner), expectedShares(amount / 4, epochId));
        assertEq(balance(sub), 0);
        assertEq(vault.pendingDepositRequest(0, sub), amount - amount / 4);
    }

    function test_pick_afterModeOff() public {
        standbyRequest(user1.addr, amount);
        propose();
        setMode(false);

        settleWith(SettleMode.Deposit, onePick(user1.addr, amount));

        assertEq(vault.pendingDepositRequest(STANDBY_REDEEM_ID, user1.addr), 0);
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
    }

    function test_pick_joinsLatestFrozenEpoch() public {
        standbyRequest(user1.addr, amount);
        propose();
        uint40 firstEpochId = vault.depositEpochId() - 2;
        settleWith(SettleMode.Redeem, new DepositPick[](0));
        // the deposit batch was not settled, so the next proposal freezes a newer epoch
        propose();
        uint40 epochId = vault.depositEpochId() - 2;
        assertGt(epochId, firstEpochId);

        settleWith(SettleMode.Deposit, onePick(user1.addr, amount));

        assertEq(vault.lastDepositRequestId(user1.addr), epochId);
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
        // the price never moved, so the pick is worth what the first holder got for the same assets
        assertEq(deposit(amount, user1.addr), shares3);
    }

    function test_claim_revertsOnStandbyWhileOpen() public {
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, new DepositPick[](0));

        vm.startPrank(user1.addr);
        vm.expectRevert(RequestIdNotClaimable.selector);
        vault.deposit(amount, user1.addr, user1.addr);
        vm.expectRevert(RequestIdNotClaimable.selector);
        vault.mint(1, user1.addr, user1.addr);
        vm.stopPrank();
    }

    /// @dev Whatever the split between full and partial picks, the shares paid out never exceed the shares minted.
    function testFuzz_picks_sharesPaidNeverExceedSharesMinted(
        uint256 assets1,
        uint256 assets2,
        uint256 pick1,
        uint256 pick2
    ) public {
        assets1 = bound(assets1, 1, 10 * amount);
        assets2 = bound(assets2, 1, 10 * amount);
        pick1 = bound(pick1, 1, assets1);
        pick2 = bound(pick2, 1, assets2);
        standbyRequest(user1.addr, assets1);
        standbyRequest(user2.addr, assets2);
        propose();
        uint256 unclaimedBefore = balance(address(vault));

        settleWith(SettleMode.Deposit, twoPicks(user1.addr, pick1, user2.addr, pick2));
        if (pick1 == assets1) deposit(pick1, user1.addr);
        if (pick2 == assets2) deposit(pick2, user2.addr);

        assertGe(balance(address(vault)), unclaimedBefore);
        assertEq(vault.standbyAssets(), assets1 - pick1 + assets2 - pick2);
        assertEq(siloAssets(), vault.standbyAssets());
    }

    // ## Closing ## //

    function test_close_settlesStandbyPool() public {
        standbyRequest(user1.addr, amount);
        propose();
        // made after the last proposal: frozen by the one that precedes close
        standbyRequest(user2.addr, amount / 2);

        closeVault();

        assertEq(siloAssets(), 0);
        assertEq(vault.standbyAssets(), 0);
        assertEq(vault.pendingDepositRequest(0, user2.addr), 0);
        assertEq(vault.claimableDepositRequest(0, user1.addr), amount);
        assertEq(vault.claimableDepositRequest(0, user2.addr), amount / 2);
        assertEq(vault.maxDeposit(user2.addr), amount / 2);

        uint256 expected = expectedShares(amount / 2, STANDBY_REDEEM_ID);
        assertGt(expected, 0);
        assertEq(deposit(amount / 2, user2.addr), expected);
        deposit(amount, user1.addr);
    }

    function test_close_settlesPartialRemainder() public {
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount / 4));
        uint256 sharesBefore = balance(user1.addr);

        closeVault();

        assertEq(vault.claimableDepositRequest(0, user1.addr), amount - amount / 4);
        uint256 expected = expectedShares(amount - amount / 4, STANDBY_REDEEM_ID);
        assertEq(deposit(amount - amount / 4, user1.addr), expected);
        assertEq(balance(user1.addr), sharesBefore + expected);
    }

    function test_close_standbyClaimedWithMint() public {
        standbyRequest(user1.addr, amount);
        closeVault();
        uint256 shares = expectedShares(amount, STANDBY_REDEEM_ID);

        vm.prank(user1.addr);
        vault.mint(shares, user1.addr, user1.addr);

        assertEq(balance(user1.addr), shares);
        assertEq(vault.maxMint(user1.addr), 0);
    }

    /// @dev With nothing to settle, close writes no settle data: the standby id must not turn claimable.
    function test_close_emptyBatchLeavesStandbyUnclaimable() public {
        standbyRequest(user1.addr, amount);
        vm.prank(user1.addr);
        vault.cancelRequestDeposit();

        closeVault();

        assertEq(vault.lastDepositRequestId(user1.addr), STANDBY_REDEEM_ID);
        assertEq(vault.claimableDepositRequest(0, user1.addr), 0);
        vm.prank(user1.addr);
        vm.expectRevert(RequestIdNotClaimable.selector);
        vault.deposit(1, user1.addr, user1.addr);
    }

    /// @dev Regular, fully picked, partially picked and closed-out deposits all claim, and the vault lends no shares.
    function test_close_everyDepositorClaimsInFull() public {
        uint256 unclaimedBefore = balance(address(vault));
        setMode(false);
        requestDeposit(amount / 2, user2.addr);
        setMode(true);
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount / 4));

        // claims user2's settled regular request, then opens a standby one
        standbyRequest(user2.addr, amount / 2);
        propose();
        settleWith(SettleMode.Deposit, twoPicks(user1.addr, amount / 4, user2.addr, amount / 2));
        closeVault();

        deposit(amount / 2, user2.addr);
        deposit(amount / 2, user1.addr);

        assertEq(vault.maxDeposit(user1.addr), 0);
        assertEq(vault.maxDeposit(user2.addr), 0);
        assertEq(siloAssets(), 0);
        assertEq(vault.standbyAssets(), 0);
        assertGe(balance(address(vault)), unclaimedBefore);
    }

    // ## Cancel ## //

    function test_cancel_beforeProposal() public {
        uint256 assetsBefore = assetBalance(user1.addr);
        standbyRequest(user1.addr, amount);

        vm.prank(user1.addr);
        vault.cancelRequestDeposit();

        assertEq(assetBalance(user1.addr), assetsBefore);
        assertEq(vault.pendingDepositRequest(STANDBY_REDEEM_ID, user1.addr), 0);
        assertEq(vault.standbyAssets(), 0);

        // a new standby request after a cancel is not frozen by the stale stamp
        standbyRequest(user2.addr, amount);
        propose();
        standbyRequest(user1.addr, 1);
        standbyRequest(user1.addr, 1);
    }

    function test_cancel_frozenOnlyBySuperOperator() public {
        uint256 assetsBefore = assetBalance(user1.addr);
        standbyRequest(user1.addr, amount);
        propose();

        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(RequestNotCancelable.selector, STANDBY_REDEEM_ID));
        vault.cancelRequestDeposit();

        vm.prank(superOperator.addr);
        vault.cancelRequestDeposit(user1.addr);
        assertEq(assetBalance(user1.addr), assetsBefore);
        assertEq(vault.standbyAssets(), 0);
    }

    function test_cancel_remainderAfterPartialPick() public {
        uint256 assetsBefore = assetBalance(user1.addr);
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, onePick(user1.addr, amount / 4));

        vm.prank(user1.addr);
        vault.cancelRequestDeposit();
        assertEq(assetBalance(user1.addr), assetsBefore - amount / 4);
        assertEq(vault.standbyAssets(), 0);
        assertEq(siloAssets(), 0);
        // the next proposal does not underflow on an empty pool
        propose();
    }

    function test_cancel_unpickedAfterSettlement() public {
        uint256 assetsBefore = assetBalance(user1.addr);
        standbyRequest(user1.addr, amount);
        standbyRequest(user2.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, onePick(user2.addr, amount));

        vm.prank(user1.addr);
        vault.cancelRequestDeposit();
        assertEq(assetBalance(user1.addr), assetsBefore);
        assertEq(vault.standbyAssets(), 0);

        // the controller is no longer locked out of deposit requests, even with the mode off
        setMode(false);
        requestDeposit(amount, user1.addr);
    }

    function test_cancel_unpickedFrozenAgainByNextProposal() public {
        standbyRequest(user1.addr, amount);
        propose();
        settleWith(SettleMode.Deposit, new DepositPick[](0));
        propose();

        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(RequestNotCancelable.selector, STANDBY_REDEEM_ID));
        vault.cancelRequestDeposit();
    }

    function test_cancel_revertsOnceSettledByClose() public {
        standbyRequest(user1.addr, amount);
        closeVault();

        vm.prank(superOperator.addr);
        vm.expectRevert(abi.encodeWithSelector(RequestNotCancelable.selector, STANDBY_REDEEM_ID));
        vault.cancelRequestDeposit(user1.addr);
    }
}
