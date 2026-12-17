// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";

contract TestMinDeposit is BaseTest {
    uint256 min;

    function setUp() public {
        setUpVault(0, 0, 0);
        dealAndApproveAndWhitelist(user1.addr);
        dealAndApproveAndWhitelist(user2.addr);
        min = 10 * 10 ** vault.underlyingDecimals();
    }

    function _setMin(
        uint256 _min
    ) internal {
        vm.prank(vault.safe());
        vault.updateMinDeposit(_min);
    }

    function _enableSync() internal {
        vm.prank(vault.safe());
        vault.updateTotalAssetsLifespan(1000);
        updateAndSettle(0);
    }

    function test_updateMinDeposit() public {
        assertEq(vault.minDeposit(), 0);

        vm.expectEmit(address(vault));
        emit MinDepositUpdated(0, min);
        _setMin(min);
        assertEq(vault.minDeposit(), min);
    }

    function test_updateMinDeposit_onlySafe() public {
        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, vault.safe()));
        vault.updateMinDeposit(min);
    }

    function test_requestDeposit_belowMin() public {
        _setMin(min);

        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.requestDeposit(min - 1, user1.addr, user1.addr);

        vm.prank(user1.addr);
        vault.requestDeposit(min, user1.addr, user1.addr);
        assertEq(vault.pendingDepositRequest(0, user1.addr), min);
    }

    function test_requestDeposit_topUpCountsPendingTotal() public {
        _setMin(min);
        requestDeposit(min, user1.addr);

        requestDeposit(1, user1.addr);
        assertEq(vault.pendingDepositRequest(0, user1.addr), min + 1);
    }

    function test_requestDeposit_topUpBelowRaisedMin() public {
        requestDeposit(min / 2, user1.addr);
        _setMin(min);

        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.requestDeposit(min / 2 - 1, user1.addr, user1.addr);

        requestDeposit(min / 2, user1.addr);
        assertEq(vault.pendingDepositRequest(0, user1.addr), min);
    }

    function test_requestDeposit_newEpochStartsFromZero() public {
        _setMin(min);
        requestDeposit(min, user1.addr);
        updateAndSettle(0);

        // the settled request is claimed, so the new one is checked alone
        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.requestDeposit(min - 1, user1.addr, user1.addr);
    }

    function test_settle_ignoresMin() public {
        requestDeposit(min / 2, user1.addr);
        _setMin(min);

        updateAndSettle(0);
        assertEq(vault.claimableDepositRequest(0, user1.addr), min / 2);

        vm.prank(user1.addr);
        vault.deposit(min / 2, user1.addr, user1.addr);
        assertGt(vault.balanceOf(user1.addr), 0);
    }

    function test_syncDeposit_belowMin() public {
        _enableSync();
        _setMin(min);

        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.syncDeposit(min - 1, user1.addr, address(0));

        vm.prank(user1.addr);
        vault.syncDeposit(min, user1.addr, address(0));
        assertEq(vault.totalAssets(), min);
    }

    function test_withEth_belowMin() public {
        if (!underlyingIsNativeToken) return;
        _enableSync();
        _setMin(1 ether);
        vm.deal(user1.addr, 2 ether);

        // the effective amount is msg.value, not the assets argument
        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.requestDeposit{value: 1 ether - 1}(1 ether, user1.addr, user1.addr);

        vm.prank(user1.addr);
        vm.expectRevert(BelowMinDeposit.selector);
        vault.syncDeposit{value: 1 ether - 1}(1 ether, user1.addr, address(0));

        vm.prank(user1.addr);
        vault.syncDeposit{value: 1 ether}(0, user1.addr, address(0));
    }
}
