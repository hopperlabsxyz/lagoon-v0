// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {SettleMode, State, SyncMode} from "@src/v1.0.0/primitives/Enums.sol";
import {Guardrails} from "@src/v1.0.0/primitives/Struct.sol";

/// @dev Covers the price per share flow and how it coexists with the total assets flow. The total assets flow
/// itself is covered by the rest of the suite, unchanged.
contract TestPricePerShare is BaseTest {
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
    }

    function propose(
        uint256 pricePerShare
    ) internal {
        vm.prank(vault.valuationManager());
        vault.proposePricePerShare(pricePerShare);
    }

    function councilPropose(
        uint256 pricePerShare
    ) internal {
        vm.prank(vault.securityCouncil());
        vault.securityCouncilProposePricePerShare(pricePerShare);
    }

    /// @dev The total assets the vault applies when it settles `pricePerShare` with the current supply.
    function totalAssetsFor(
        uint256 pricePerShare
    ) internal view returns (uint256) {
        uint256 virtualTotalAssets =
            Math.mulDiv(pricePerShare, vault.totalSupply() + 10 ** vault.decimalsOffset(), 10 ** vault.decimals());
        return virtualTotalAssets == 0 ? 0 : virtualTotalAssets - 1;
    }

    function settleAt(
        uint256 pricePerShare
    ) internal {
        dealAmountAndApprove(vault.safe(), totalAssetsFor(pricePerShare));
        vm.prank(vault.safe());
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function initiateClosing() internal {
        vm.prank(vault.owner());
        vault.initiateClosing();
    }

    function closeAt(
        uint256 pricePerShare
    ) internal {
        dealAmountAndApprove(vault.safe(), totalAssetsFor(pricePerShare));
        vm.prank(vault.safe());
        vault.closeAtPricePerShare(pricePerShare);
    }

    function expireTotalAssets() internal {
        vm.prank(vault.safe());
        vault.expireTotalAssets();
    }

    function currentPrice() internal view returns (uint256) {
        return vault.convertToAssets(10 ** vault.decimals());
    }

    /// @dev Requests deposits of 50,000 and 30,000 units from user1 and user2.
    function requestTwoDeposits() internal returns (uint256 assets1, uint256 assets2) {
        assets1 = 50_000 * 10 ** vault.underlyingDecimals();
        assets2 = 30_000 * 10 ** vault.underlyingDecimals();
        dealAmountAndApprove(user1.addr, assets1);
        dealAmountAndApprove(user2.addr, assets2);
        requestDeposit(assets1, user1.addr);
        requestDeposit(assets2, user2.addr);
    }

    // ******************** conversion ******************** //

    function _appliesProposedPrice(
        uint8 decimals_
    ) internal {
        seed(decimals_);
        uint256 pricePerShare = currentPrice() * 11 / 10 + 7;
        propose(pricePerShare);
        vm.warp(block.timestamp + 1 days);
        settleAt(pricePerShare);

        // the price applies exactly or one unit below
        assertLe(currentPrice(), pricePerShare);
        assertGe(currentPrice() + 1, pricePerShare);
    }

    function test_appliesProposedPrice_6Decimals() public {
        _appliesProposedPrice(6);
    }

    function test_appliesProposedPrice_18Decimals() public {
        _appliesProposedPrice(18);
    }

    function test_appliesProposedPrice_36Decimals() public {
        _appliesProposedPrice(36);
    }

    /// @dev With at least one whole share outstanding, the applied price is the proposed one or one unit below.
    function testFuzz_appliedPriceWithinOneUnit(
        uint8 decimals_,
        uint256 assets,
        uint256 pricePerShare
    ) public {
        decimals_ = uint8(bound(decimals_, 6, 36));
        enableWhitelist = false;
        _useMockUnderlying(decimals_);
        setUpVault(0, 0, 0);
        uint256 oneUnit = 10 ** decimals_;
        assets = bound(assets, oneUnit, 1e12 * oneUnit);
        dealAmountAndApprove(user1.addr, assets);
        requestDeposit(assets, user1.addr);
        updateAndSettle(0);

        pricePerShare = bound(pricePerShare, 1, 1e6 * oneUnit);
        // the council path skips the guardrails, so any price can be proposed
        councilPropose(pricePerShare);
        settleAt(pricePerShare);

        // fees price shares rounded up, so that price must not pass the proposal either
        uint256 oneShare = 10 ** vault.decimals();
        assertLe(vault.convertToAssetsWithRounding(oneShare, Math.Rounding.Ceil), pricePerShare);
        assertGe(currentPrice() + 1, pricePerShare);
    }

    function test_emptyVault_decimalPriceRoundsDownToWholeUnits() public {
        enableWhitelist = false;
        _useMockUnderlying(6);
        setUpVault(0, 0, 0);
        (uint256 assets1,) = requestTwoDeposits();
        uint256 pricePerShare = 11 * 10 ** (vault.underlyingDecimals() - 1);
        propose(pricePerShare);
        settleAt(pricePerShare);

        uint256 wholeUnit = 10 ** vault.underlyingDecimals();
        assertEq(deposit(assets1, user1.addr), assets1 * 10 ** vault.decimals() / wholeUnit);
        assertApproxEqAbs(currentPrice(), wholeUnit, 1);
    }

    /// @dev Once a dead deposit has minted shares, a decimal price applies (exactly or one unit below).
    function test_afterDeadDeposit_decimalPriceApplies() public {
        seed(6);
        deposit(vault.maxDeposit(user1.addr), user1.addr);
        (uint256 assets1, uint256 assets2) = requestTwoDeposits();
        uint256 pricePerShare = 11 * 10 ** (vault.underlyingDecimals() - 1);
        propose(pricePerShare);
        settleAt(pricePerShare);

        uint256 oneShare = 10 ** vault.decimals();
        assertApproxEqRel(deposit(assets1, user1.addr), assets1 * oneShare / pricePerShare, 1e12);
        assertApproxEqRel(deposit(assets2, user2.addr), assets2 * oneShare / pricePerShare, 1e12);
        assertLe(vault.balanceOf(address(vault)), 1, "claims leave more than rounding dust");
        assertApproxEqAbs(currentPrice(), pricePerShare, 1);
    }

    function test_totalLoss_zeroPriceAppliesZeroTotalAssets() public {
        seed(6);
        councilPropose(0);
        vm.warp(block.timestamp + 1 days);
        settleAt(0);
        assertEq(vault.totalAssets(), 0);
    }

    // ******************** proposal ******************** //

    function test_propose_emitsEventAndSetsView() public {
        seed(6);
        assertEq(vault.proposedPricePerShare(), type(uint256).max);
        uint256 pricePerShare = currentPrice();

        vm.expectEmit(address(vault));
        emit PricePerShareProposed(pricePerShare);
        propose(pricePerShare);
        assertEq(vault.proposedPricePerShare(), pricePerShare);

        settleAt(pricePerShare);
        assertEq(vault.proposedPricePerShare(), type(uint256).max);
        assertEq(vault.newTotalAssets(), type(uint256).max, "total assets slot not cleared");
    }

    /// @dev Unlike a total assets proposal, a price can be proposed while the valuation is valid.
    function test_propose_doesNotRequireExpiredValuation() public {
        seed(6);
        assertTrue(vault.isTotalAssetsValid());

        vm.prank(vault.valuationManager());
        vm.expectRevert(ValuationUpdateNotAllowed.selector);
        vault.updateNewTotalAssets(1);

        propose(currentPrice());
        assertTrue(vault.isTotalAssetsValid());
    }

    function test_propose_onlyValuationManager() public {
        seed(6);
        vm.expectRevert(abi.encodeWithSelector(OnlyValuationManager.selector, vault.valuationManager()));
        vault.proposePricePerShare(1);
    }

    function test_councilPropose_onlySecurityCouncil() public {
        seed(6);
        vm.expectRevert(abi.encodeWithSelector(OnlySecurityCouncil.selector, vault.securityCouncil()));
        vault.securityCouncilProposePricePerShare(1);
    }

    function test_propose_revertsAboveUint248() public {
        enableWhitelist = false;
        _useMockUnderlying(6);
        setUpVault(0, 0, 0);
        uint256 pricePerShare = uint256(type(uint248).max) + 1;
        vm.prank(vault.valuationManager());
        vm.expectRevert(abi.encodeWithSelector(SafeCast.SafeCastOverflowedUintDowncast.selector, 248, pricePerShare));
        vault.proposePricePerShare(pricePerShare);
    }

    function test_propose_revertsWhenPaused() public {
        seed(6);
        vm.prank(vault.owner());
        vault.pause();

        vm.prank(vault.valuationManager());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.proposePricePerShare(1);

        vm.prank(vault.securityCouncil());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.securityCouncilProposePricePerShare(1);
    }

    function test_propose_guardrails() public {
        seed(6);
        vm.warp(block.timestamp + 12);
        vm.startPrank(vault.securityCouncil());
        vault.updateActivated(true);
        vault.updateGuardrails(Guardrails({upperRate: ratePerYearToBips(1), lowerRate: negRatePerYearToBips(-2)}));
        vm.stopPrank();

        uint256 pricePerShare = currentPrice();
        vm.prank(vault.valuationManager());
        vm.expectRevert(GuardrailsViolation.selector);
        vault.proposePricePerShare(pricePerShare * 2);

        // the same price passes without guardrails, through the council
        councilPropose(pricePerShare * 2);
        assertEq(vault.proposedPricePerShare(), pricePerShare * 2);

        // an unchanged price is within the guardrails
        propose(pricePerShare);
        assertEq(vault.proposedPricePerShare(), pricePerShare);
    }

    // ******************** settlement ******************** //

    function test_settle_emitsTotalAssetsUpdated() public {
        seed(6);
        uint256 pricePerShare = currentPrice() * 11 / 10;
        propose(pricePerShare);
        uint256 expectedTotalAssets = totalAssetsFor(pricePerShare);
        dealAmountAndApprove(vault.safe(), expectedTotalAssets);

        vm.prank(vault.safe());
        vm.expectEmit(address(vault));
        emit TotalAssetsUpdated(expectedTotalAssets);
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
        assertEq(vault.totalAssets(), expectedTotalAssets);
    }

    function test_settle_revertsOnWrongPrice() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);
        vm.prank(vault.safe());
        vm.expectRevert(WrongPricePerShare.selector);
        vault.settleAtPricePerShare(pricePerShare + 1, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_settle_revertsWhenNoPricePending() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        vm.prank(vault.safe());
        vm.expectRevert(PricePerShareMissing.selector);
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_settle_onlySafe() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_settle_revertsWhenPaused() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);
        vm.prank(vault.owner());
        vault.pause();

        vm.prank(vault.safe());
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    /// @dev Picks go through the price flow as through the total assets flow.
    function test_settle_withPick() public {
        seed(6);
        uint256 shares = deposit(vault.maxDeposit(user1.addr), user1.addr);
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(true);
        vm.prank(user1.addr);
        vault.requestRedeem(shares / 2, user1.addr, user1.addr);

        // the proposal freezes the standby request, which makes it pickable
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);
        RedeemPick[] memory picks = new RedeemPick[](1);
        picks[0] = RedeemPick(user1.addr, shares / 2);
        dealAmountAndApprove(vault.safe(), totalAssetsFor(pricePerShare));
        vm.prank(vault.safe());
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Redeem, new DepositPick[](0), picks);

        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares / 2, "full pick not claimable");
    }

    function test_syncDepositInWindow_keepsProposedPrice() public {
        seed(6);
        uint256 oldPrice = currentPrice();
        uint256 pricePerShare = oldPrice * 11 / 10;
        propose(pricePerShare);

        // sync stays open at the current price while the proposal is pending
        uint256 assets = 1000 * 10 ** vault.underlyingDecimals();
        dealAmountAndApprove(user2.addr, assets);
        vm.prank(user2.addr);
        uint256 shares = vault.syncDeposit(assets, user2.addr, address(0));
        assertApproxEqAbs(vault.convertToAssets(shares), assets, 1, "sync deposit not at the current price");

        settleAt(pricePerShare);
        assertLe(currentPrice(), pricePerShare);
        assertGe(currentPrice() + 1, pricePerShare);
    }

    // ******************** coexistence with the total assets flow ******************** //

    /// @dev The price flow cannot settle a total assets proposal, and the other way round.
    function test_flowsDoNotSettleEachOther() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);

        // a pending price is not a pending total assets value
        vm.prank(vault.safe());
        vm.expectRevert(NewTotalAssetsMissing.selector);
        vault.settle(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
        settleAt(pricePerShare);

        expireTotalAssets();
        uint256 newTotalAssets = vault.totalAssets();
        updateNewTotalAssets(newTotalAssets);

        // a pending total assets value is not a pending price
        vm.prank(vault.safe());
        vm.expectRevert(PricePerShareMissing.selector);
        vault.settleAtPricePerShare(newTotalAssets, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
        settle();
    }

    /// @dev The latest proposal wins: a total assets proposal drops a pending price.
    function test_totalAssetsProposal_dropsPendingPrice() public {
        seed(6);
        uint256 pricePerShare = currentPrice() * 11 / 10;
        propose(pricePerShare);

        expireTotalAssets();
        uint256 newTotalAssets = vault.totalAssets() * 12 / 10;
        updateNewTotalAssets(newTotalAssets);
        assertEq(vault.proposedPricePerShare(), type(uint256).max, "price still pending");

        vm.prank(vault.safe());
        vm.expectRevert(PricePerShareMissing.selector);
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));

        settle();
        assertEq(vault.totalAssets(), newTotalAssets);
    }

    /// @dev The latest proposal wins: a price proposal drops a pending total assets value.
    function test_priceProposal_dropsPendingTotalAssets() public {
        seed(6);
        expireTotalAssets();
        uint256 newTotalAssets = vault.totalAssets() * 12 / 10;
        updateNewTotalAssets(newTotalAssets);

        uint256 pricePerShare = currentPrice() * 11 / 10;
        propose(pricePerShare);
        assertEq(vault.newTotalAssets(), type(uint256).max, "total assets still pending");

        vm.prank(vault.safe());
        vm.expectRevert(NewTotalAssetsMissing.selector);
        vault.settle(newTotalAssets, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));

        settleAt(pricePerShare);
        assertApproxEqAbs(currentPrice(), pricePerShare, 1);
    }

    /// @dev The two flows can alternate from one valuation to the next.
    function test_flowsAlternate() public {
        seed(6);
        uint256 pricePerShare = currentPrice() * 11 / 10;
        propose(pricePerShare);
        settleAt(pricePerShare);
        assertApproxEqAbs(currentPrice(), pricePerShare, 1);

        expireTotalAssets();
        uint256 newTotalAssets = vault.totalAssets() * 2;
        updateAndSettle(newTotalAssets);
        assertEq(vault.totalAssets(), newTotalAssets);

        pricePerShare = currentPrice() * 9 / 10;
        propose(pricePerShare);
        settleAt(pricePerShare);
        assertApproxEqAbs(currentPrice(), pricePerShare, 1);
    }

    // ******************** closing ******************** //

    /// @dev initiateClosing proposes the pending price again, which freezes the requests made since.
    function test_close_settlesRequestMadeAfterTheProposal() public {
        seed(6);
        uint256 shares = deposit(vault.maxDeposit(user1.addr), user1.addr);
        uint256 pricePerShare = currentPrice() * 11 / 10;
        propose(pricePerShare);
        requestRedeem(shares / 2, user1.addr);

        vm.expectEmit(address(vault));
        emit PricePerShareProposed(pricePerShare);
        initiateClosing();
        assertEq(vault.proposedPricePerShare(), pricePerShare);

        closeAt(pricePerShare);
        assertEq(uint256(vault.state()), uint256(State.Closed));
        assertEq(vault.claimableRedeemRequest(0, user1.addr), shares / 2, "request not settled by the closing");
        assertEq(vault.proposedPricePerShare(), type(uint256).max);
    }

    function test_close_revertsOnWrongOrMissingPrice() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        initiateClosing();

        vm.prank(vault.safe());
        vm.expectRevert(PricePerShareMissing.selector);
        vault.closeAtPricePerShare(pricePerShare);

        propose(pricePerShare);
        vm.prank(vault.safe());
        vm.expectRevert(WrongPricePerShare.selector);
        vault.closeAtPricePerShare(pricePerShare + 1);

        // a pending price is not a pending total assets value
        vm.prank(vault.safe());
        vm.expectRevert(NewTotalAssetsMissing.selector);
        vault.close(pricePerShare);
    }

    function test_close_onlySafeAndOnlyClosing() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);

        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.closeAtPricePerShare(pricePerShare);

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(NotClosing.selector, State.Open));
        vault.closeAtPricePerShare(pricePerShare);

        initiateClosing();
        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(NotOpen.selector, State.Closing));
        vault.settleAtPricePerShare(pricePerShare, SettleMode.Both, new DepositPick[](0), new RedeemPick[](0));
    }

    function test_propose_revertsWhenClosed() public {
        seed(6);
        uint256 pricePerShare = currentPrice();
        propose(pricePerShare);
        initiateClosing();
        closeAt(pricePerShare);

        vm.prank(vault.valuationManager());
        vm.expectRevert(Closed.selector);
        vault.proposePricePerShare(pricePerShare);

        vm.prank(vault.securityCouncil());
        vm.expectRevert(Closed.selector);
        vault.securityCouncilProposePricePerShare(pricePerShare);
    }

    // ******************** management fee cap ******************** //

    function test_totalLoss_withManagementFee_takesNoFee() public {
        seed(6, 200);
        councilPropose(0);
        vm.warp(block.timestamp + 1 days);
        settleAt(0);
        assertEq(vault.totalAssets(), 0);
        assertEq(vault.balanceOf(vault.feeReceiver()), 0);
    }

    function test_nearTotalLoss_managementFeeCappedAtTotalAssets() public {
        seed(6, 200);
        councilPropose(1);
        vm.warp(block.timestamp + 1 days);
        uint256 remaining = totalAssetsFor(1);
        settleAt(1);
        // the fee due exceeds what is left, so the fee receiver ends up with almost all of it
        assertApproxEqRel(vault.convertToAssets(vault.balanceOf(vault.feeReceiver())), remaining, 0.01e18);
    }

    // ******************** sync in the window ******************** //

    function seedWindow() internal {
        seed(6);
        uint256 claimable = vault.claimableDepositRequest(0, user1.addr);
        vm.prank(user1.addr);
        vault.deposit(claimable, user1.addr);
        vm.prank(vault.safe());
        vault.setSyncMode(SyncMode.Both);
        propose(1.1e6);
    }

    function test_syncDepositInWindow_appliesPriceTimesSupply() public {
        seedWindow();
        dealAmountAndApprove(user2.addr, 10_000e6);
        vm.prank(user2.addr);
        vault.syncDeposit(10_000e6, user2.addr, address(0));

        settleAt(1.1e6);
        // 110,000 shares at 1.10, while the vault really holds 120,000
        assertApproxEqAbs(vault.totalAssets(), 121_000e6, 2);
    }

    function test_syncRedeemInWindow_atCurrentPrice_appliesPriceTimesSupply() public {
        seedWindow();
        uint256 shares = vault.balanceOf(user1.addr) / 10;
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);
        assertApproxEqAbs(assets, 10_000e6, 1, "sync redeem not at the current price");

        settleAt(1.1e6);
        // 90,000 shares at 1.10, while the vault really holds 100,000
        assertApproxEqAbs(vault.totalAssets(), 99_000e6, 2);
    }
}
