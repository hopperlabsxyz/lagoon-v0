// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";

import {BaseTest} from "./Base.sol";

/// @notice Auto-claim consent (audit L-5): only the controller's own request can trigger its claim.
contract TestAutoClaimConsent is BaseTest {
    uint256 amount;

    function setUp() public {
        enableWhitelist = false;
        setUpVault(0, 0, 0);
        dealAndApprove(user1.addr);
        dealAndApprove(user2.addr);
        amount = assetBalance(user1.addr) / 2;
    }

    /// @dev user1 ends up with a claimable deposit; user2 holds shares.
    function _settleClaimables() internal {
        requestDeposit(amount, user1.addr);
        requestDeposit(amount, user2.addr);
        updateAndSettle(0);
        vm.warp(block.timestamp + 1);
        deposit(amount, user2.addr);
    }

    function test_requestDeposit_byStranger_revertsWhenControllerHasClaimable() public {
        _settleClaimables();
        uint256 claimable = vault.claimableDepositRequest(0, user1.addr);
        assertGt(claimable, 0);

        vm.prank(user2.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, user1.addr));
        vault.requestDeposit(1, user1.addr, user2.addr);

        assertEq(vault.claimableDepositRequest(0, user1.addr), claimable, "claimable must be untouched");
        assertEq(balance(user1.addr), 0, "nothing was claimed for the controller");
    }

    function test_requestRedeem_byStranger_revertsWhenControllerHasClaimable() public {
        _settleClaimables();
        deposit(amount, user1.addr);
        requestRedeem(balance(user1.addr), user1.addr);
        updateAndSettle(vault.totalAssets());
        uint256 claimable = vault.claimableRedeemRequest(0, user1.addr);
        assertGt(claimable, 0);
        uint256 assetsBefore = assetBalance(user1.addr);

        vm.prank(user2.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, user1.addr));
        vault.requestRedeem(1, user1.addr, user2.addr);

        assertEq(vault.claimableRedeemRequest(0, user1.addr), claimable, "claimable must be untouched");
        assertEq(assetBalance(user1.addr), assetsBefore, "nothing was claimed for the controller");
    }

    /// @dev An operator can't claim through a request either; it claims first, then requests.
    function test_requestDeposit_byOperator_claimsFirstThenRequests() public {
        _settleClaimables();
        vm.prank(user1.addr);
        vault.setOperator(user2.addr, true);

        vm.prank(user2.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, user1.addr));
        vault.requestDeposit(1, user1.addr, user2.addr);

        uint256 claimable = vault.claimableDepositRequest(0, user1.addr);
        vm.startPrank(user2.addr);
        vault.deposit(claimable, user1.addr, user1.addr);
        vault.requestDeposit(1, user1.addr, user2.addr);
        vm.stopPrank();

        assertGt(balance(user1.addr), 0, "shares claimed to the controller");
        assertEq(vault.pendingDepositRequest(0, user1.addr), 1);
    }

    function test_requestDeposit_bySuperOperator_revertsWhenControllerHasClaimable() public {
        _settleClaimables();
        dealAndApprove(superOperator.addr);

        vm.prank(superOperator.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, user1.addr));
        vault.requestDeposit(1, user1.addr, superOperator.addr);
    }

    /// @dev Unchanged behaviour: with nothing to claim, a request on behalf of another controller is allowed.
    function test_requestDeposit_byStranger_allowedWhenNothingClaimable() public {
        vm.prank(user2.addr);
        vault.requestDeposit(1, user1.addr, user2.addr);
        assertEq(vault.pendingDepositRequest(0, user1.addr), 1);
    }

    /// @dev End to end: the controller claims the full amount themselves after the refused attempt.
    function test_controller_stillClaimsAfterRefusedStrangerRequest() public {
        _settleClaimables();
        vm.prank(user2.addr);
        vm.expectRevert(abi.encodeWithSelector(ManualClaimRequired.selector, user1.addr));
        vault.requestDeposit(1, user1.addr, user2.addr);

        deposit(vault.claimableDepositRequest(0, user1.addr), user1.addr);
        assertEq(vault.claimableDepositRequest(0, user1.addr), 0);
        assertGt(balance(user1.addr), 0);
    }
}
