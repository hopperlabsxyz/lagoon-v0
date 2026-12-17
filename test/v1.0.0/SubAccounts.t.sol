// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {MockSanctionsList} from "./mocks/MockSanctionsList.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SanctionsList} from "@src/v1.0.0/interfaces/SanctionsList.sol";
import {AccessMode, SettleMode, TransferMode} from "@src/v1.0.0/primitives/Enums.sol";

contract TestSubAccounts is BaseTest {
    // account 0 of the test prefix: 0xbeef followed by zeros
    uint160 constant PREFIX = uint160(0xBEEF) << 144;
    uint256 constant AMOUNT = 1000e18;

    address subOwner = account(0x0001);
    address sub = account(0x0002);
    address sub2 = account(0x0003);

    function setUp() public {
        enableWhitelist = false;
        _useMockUnderlying(18);
        setUpVault(0, 0, 0, 0, 0);
        dealAmountAndApprove(subOwner, AMOUNT * 10);
    }

    // ## Helpers ## //

    function account(
        uint16 id
    ) internal pure returns (address) {
        return address(PREFIX | id);
    }

    function requestDepositFor(
        address caller,
        address controller,
        uint256 assets
    ) internal {
        vm.prank(caller);
        vault.requestDeposit(assets, controller, caller);
    }

    function settleAll() internal {
        updateAndSettle(vault.totalAssets());
    }

    function depositThrough(
        address caller,
        address controller
    ) internal returns (uint256 shares) {
        requestDepositFor(caller, controller, AMOUNT);
        settleAll();
        vm.prank(caller);
        shares = vault.deposit(AMOUNT, caller, controller);
    }

    // ## Operator rule ## //

    function test_ownerAtAnyAccountId_actsForItsSubAccounts() public {
        uint16[4] memory ids = [uint16(0x0000), 0x00ff, 0x0100, 0xffff];
        for (uint256 i; i < ids.length; i++) {
            address o = account(ids[i]);
            address s = account(ids[i] ^ 0x8000);
            dealAmountAndApprove(o, AMOUNT);
            assertTrue(vault.isOperator(s, o));

            uint256 shares = depositThrough(o, s);
            assertEq(balance(o), shares);
            assertEq(balance(s), 0);

            vm.prank(o);
            vault.requestRedeem(shares, s, o);
            settleAll();
            uint256 before = assetBalance(o);
            vm.prank(o);
            vault.redeem(shares, o, s);
            assertGt(assetBalance(o), before);
            assertEq(assetBalance(s), 0);
        }
    }

    function test_otherPrefix_isNotOperator() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        settleAll();
        assertFalse(vault.isOperator(sub, user1.addr));
        vm.prank(user1.addr);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.deposit(AMOUNT, user1.addr, sub);
    }

    function test_subAccountWithCode_isNotActedFor() public {
        vm.etch(sub, hex"00");
        assertFalse(vault.isOperator(sub, subOwner));
        requestDepositFor(subOwner, sub, AMOUNT);
        settleAll();
        vm.prank(subOwner);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.deposit(AMOUNT, subOwner, sub);
    }

    function test_ownerWithCode_actsForSubAccounts_butNotTheReverse() public {
        vm.etch(subOwner, hex"00");
        assertTrue(vault.isOperator(sub, subOwner));
        assertFalse(vault.isOperator(subOwner, sub));
        uint256 shares = depositThrough(subOwner, sub);
        assertEq(balance(subOwner), shares);
    }

    // ## Blocked owner ## //

    function test_blockedOwner_cannotActThroughSubAccount() public {
        // an exact entry blocks the owner, not its sub-accounts
        blacklist(subOwner);
        assertTrue(vault.isAllowed(sub));
        vm.prank(subOwner);
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, subOwner));
        vault.requestDeposit(AMOUNT, sub, subOwner);
    }

    function test_blockedOwner_cannotRedeemSubAccountSharesOnClosedVault() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        settleAll();
        vm.prank(subOwner);
        uint256 shares = vault.deposit(AMOUNT, sub, sub);
        vm.prank(vault.owner());
        vault.initiateClosing();
        updateAndClose(vault.totalAssets());

        blacklist(subOwner);
        vm.prank(subOwner);
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, subOwner));
        vault.redeem(shares, user1.addr, sub);
    }

    function test_sanctionedOwner_cannotActThroughSubAccount() public {
        MockSanctionsList sanctions = new MockSanctionsList();
        vm.prank(vault.whitelistManager());
        vault.setExternalSanctionsList(SanctionsList(address(sanctions)));
        sanctions.setSanctioned(subOwner, true);

        assertTrue(vault.isAllowed(sub));
        vm.prank(subOwner);
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, subOwner));
        vault.requestDeposit(AMOUNT, sub, subOwner);
    }

    // ## Accounts with code sharing a prefix (OP Stack predeploys) ## //

    function test_opStack_messengerCannotTakeBridgeShares() public {
        address messenger = 0x4200000000000000000000000000000000000007;
        address bridge = 0x4200000000000000000000000000000000000010;
        vm.etch(messenger, hex"00");
        vm.etch(bridge, hex"00");

        uint256 shares = depositThrough(subOwner, subOwner);
        vm.prank(subOwner);
        IERC20(address(vault)).transfer(bridge, shares);
        assertFalse(vault.isOperator(bridge, messenger));

        vm.prank(messenger);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, messenger, 0, shares));
        vault.requestRedeem(shares, user1.addr, bridge);

        vm.prank(vault.owner());
        vault.initiateClosing();
        updateAndClose(vault.totalAssets());
        vm.prank(messenger);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, messenger, 0, shares));
        vault.redeem(shares, user1.addr, bridge);
    }

    // ## Whitelist and blacklist ## //

    function test_whitelist_prefixEntry_coversWholePrefix() public {
        vm.prank(vault.owner());
        vault.switchAccessMode(AccessMode.Whitelist);
        address coded = account(0x0004);
        vm.etch(coded, abi.encodePacked(hex"ef0100", address(0xDe1E9a7E)));

        whitelist(account(0));
        assertTrue(vault.isAllowed(subOwner));
        assertTrue(vault.isAllowed(sub));
        assertTrue(vault.isAllowed(coded));
        assertFalse(vault.isAllowed(user1.addr));

        unwhitelist(account(0));
        assertFalse(vault.isAllowed(subOwner));
        assertFalse(vault.isAllowed(sub));
    }

    function test_whitelist_exactEntry_coversOnlyItsAddress() public {
        vm.prank(vault.owner());
        vault.switchAccessMode(AccessMode.Whitelist);
        whitelist(sub);
        assertTrue(vault.isAllowed(sub));
        assertFalse(vault.isAllowed(subOwner));
        assertFalse(vault.isAllowed(sub2));
    }

    function test_blacklist_prefixEntry_coversWholePrefix() public {
        blacklist(account(0));
        // the owner gains code with an EIP-7702 delegation and stays blacklisted
        vm.etch(subOwner, abi.encodePacked(hex"ef0100", address(0xDe1E9a7E)));
        assertFalse(vault.isAllowed(subOwner));
        assertFalse(vault.isAllowed(sub));

        unblacklist(account(0));
        assertTrue(vault.isAllowed(subOwner));
        assertTrue(vault.isAllowed(sub));
    }

    function test_blacklist_exactEntry_coversOnlyItsAddress() public {
        blacklist(subOwner);
        assertFalse(vault.isAllowed(subOwner));
        assertTrue(vault.isAllowed(sub));
    }

    function test_opStack_whitelistingBridgeDoesNotWhitelistMessenger() public {
        address messenger = 0x4200000000000000000000000000000000000007;
        address bridge = 0x4200000000000000000000000000000000000010;
        vm.etch(messenger, hex"00");
        vm.etch(bridge, hex"00");
        vm.prank(vault.owner());
        vault.switchAccessMode(AccessMode.Whitelist);
        whitelist(bridge);
        assertFalse(vault.isAllowed(messenger));
    }

    // ## Prefix owner ## //

    function test_registry_ownerRequestRecordsWholePrefixOnce() public {
        vm.expectEmit(address(vault));
        emit SubAccountOwnerRegistered(subOwner);
        requestDepositFor(subOwner, sub, AMOUNT);
        assertTrue(vault.isSubAccount(sub));
        // never touched by its owner, still known as a sub-account
        assertTrue(vault.isSubAccount(sub2));
        assertFalse(vault.isSubAccount(subOwner));

        vm.recordLogs();
        requestDepositFor(subOwner, sub2, AMOUNT);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; i++) {
            assertNotEq(logs[i].topics[0], SubAccountOwnerRegistered.selector);
        }
    }

    function test_registry_ignoresStrangersSelfAndCode() public {
        dealAmountAndApprove(user1.addr, AMOUNT);
        requestDepositFor(user1.addr, sub, AMOUNT);
        dealAmountAndApprove(superOperator.addr, AMOUNT);
        requestDepositFor(superOperator.addr, sub2, AMOUNT);
        requestDepositFor(subOwner, subOwner, AMOUNT);
        vm.etch(account(0x0004), hex"00");
        requestDepositFor(subOwner, account(0x0004), AMOUNT);
        assertFalse(vault.isSubAccount(sub));
        assertFalse(vault.isSubAccount(sub2));
    }

    function test_unknownPrefix_strangerCannotForceTheClaim() public {
        dealAmountAndApprove(user1.addr, AMOUNT * 2);
        requestDepositFor(user1.addr, sub, AMOUNT);
        settleAll();
        uint256 shares = vault.claimableDepositRequest(0, sub);

        // user1 is not `sub`, so its request can't claim for `sub`
        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, sub));
        vault.requestDeposit(AMOUNT, sub, user1.addr);

        // the controller still claims its shares
        vm.prank(sub);
        assertEq(vault.deposit(AMOUNT, sub, sub), shares);
    }

    // ## No auto-claim ## //

    function test_requestDeposit_revertsUntilManualClaim() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        settleAll();
        vm.prank(subOwner);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, sub));
        vault.requestDeposit(AMOUNT, sub, subOwner);

        // the owner chooses the receiver, here the sub-account itself
        vm.prank(subOwner);
        uint256 shares = vault.deposit(AMOUNT, sub, sub);
        requestDepositFor(subOwner, sub, AMOUNT);
        assertEq(balance(sub), shares);
    }

    function test_requestRedeem_revertsUntilManualClaim() public {
        uint256 shares = depositThrough(subOwner, sub);
        vm.prank(subOwner);
        vault.requestRedeem(shares / 2, sub, subOwner);
        settleAll();
        vm.prank(subOwner);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, sub));
        vault.requestRedeem(shares / 2, sub, subOwner);

        uint256 before = assetBalance(subOwner);
        vm.startPrank(subOwner);
        vault.redeem(vault.claimableRedeemRequest(0, sub), subOwner, sub);
        vault.requestRedeem(shares / 2, sub, subOwner);
        vm.stopPrank();
        assertGt(assetBalance(subOwner), before);
        assertEq(assetBalance(sub), 0);
    }

    // ## The vault pays the owner ## //

    function test_cancelRequestDeposit_paysOwnerWhoeverCalls() public {
        uint256 before = assetBalance(subOwner);
        requestDepositFor(subOwner, sub, AMOUNT);
        vm.prank(superOperator.addr);
        vault.cancelRequestDeposit(sub);
        assertEq(assetBalance(subOwner), before);
        assertEq(assetBalance(sub), 0);
    }

    function test_cancelRequestDeposit_revertsWhenOwnerNotAllowed() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        blacklist(subOwner);
        vm.prank(subOwner);
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, subOwner));
        vault.cancelRequestDeposit(sub);
    }

    function test_superOperator_onUntouchedSubAccount_paysOwner() public {
        uint256 shares = depositThrough(subOwner, sub);
        // sub2 receives shares without its owner ever acting for it
        vm.prank(subOwner);
        vault.transfer(sub2, shares);
        vm.startPrank(superOperator.addr);
        vault.requestRedeem(shares, sub2, sub2);
        vault.cancelRequestRedeem(sub2);
        vm.stopPrank();
        assertEq(balance(subOwner), shares);
        assertEq(balance(sub2), 0);
    }

    function test_sharesOnSubAccount_broughtBackWithoutAllowance() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        settleAll();
        vm.startPrank(subOwner);
        uint256 shares = vault.deposit(AMOUNT, sub, sub);
        vault.requestRedeem(shares, subOwner, sub);
        vault.cancelRequestRedeem(subOwner);
        vm.stopPrank();
        assertEq(balance(subOwner), shares);
        assertEq(balance(sub), 0);
    }

    // ## Safe and cherry-pick ## //

    function setMode(
        bool enabled
    ) internal {
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(enabled);
    }

    function list(
        address a
    ) internal pure returns (address[] memory l) {
        l = new address[](1);
        l[0] = a;
    }

    function test_transfersDisabled_sharesOnSubAccountStillBroughtBack() public {
        vm.prank(vault.owner());
        vault.setTransferMode(TransferMode.Disabled);
        test_sharesOnSubAccount_broughtBackWithoutAllowance();
    }

    function test_claimOnBehalf_revertsOnSubAccount() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        settleAll();
        vm.startPrank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, sub));
        vault.claimSharesOnBehalf(list(sub));
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, sub));
        vault.claimAssetsOnBehalf(list(sub));
        vm.stopPrank();
    }

    function test_claimOnBehalf_paysRegularControllers() public {
        requestDepositFor(subOwner, sub, AMOUNT);
        requestDepositFor(subOwner, subOwner, AMOUNT);
        settleAll();
        vm.prank(vault.safe());
        vault.claimSharesOnBehalf(list(subOwner));
        assertGt(balance(subOwner), 0);
    }

    function test_cherryPick_partialPickPaysOwner() public {
        uint256 shares = depositThrough(subOwner, sub);
        setMode(true);
        vm.prank(subOwner);
        vault.requestRedeem(shares, sub, subOwner);

        updateNewTotalAssets(vault.totalAssets());
        vm.warp(block.timestamp + 1 days);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 newTotalAssets = vault.newTotalAssets();
        RedeemPick[] memory picks = new RedeemPick[](1);
        picks[0] = RedeemPick(sub, shares / 2);
        uint256 before = assetBalance(subOwner);
        vm.prank(vault.safe());
        vault.settle(newTotalAssets, SettleMode.Redeem, new DepositPick[](0), picks);
        assertGt(assetBalance(subOwner), before);
        assertEq(assetBalance(sub), 0);
        assertEq(vault.pendingRedeemRequest(type(uint40).max - 1, sub), shares - shares / 2);
    }

    function test_closed_claimAssetsOnBehalf_revertsOnSubAccount() public {
        uint256 shares = depositThrough(subOwner, sub);
        setMode(true);
        vm.prank(subOwner);
        vault.requestRedeem(shares, sub, subOwner);
        vm.prank(vault.owner());
        vault.initiateClosing();
        updateAndClose(vault.totalAssets());

        vm.prank(vault.safe());
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, sub));
        vault.claimAssetsOnBehalf(list(sub));
    }
}
