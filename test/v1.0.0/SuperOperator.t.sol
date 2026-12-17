// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AccessMode} from "@src/v1.0.0/primitives/Enums.sol";

// Here are the various situations to test:
// [x] requestDeposit() for pfr. Gave up. should revert
// [x] requestDepositWithReferral() for pfr. Gave up. should revert
// [x] requestRedeem() for pfr. Gave up. should revert
// [x] deposit() for pfr. Gave up. should revert
// [x] mint() for pfr. Gave up. should revert
// [x] redeem() for pfr. Gave up. should revert
// [x] withdraw() for pfr. Gave up. should revert
// [x] requestDeposit() for pfr. should revert
// [x] requestDepositWithReferral() for pfr. should revert
// [x] requestRedeem() for pfr. should revert
// [x] deposit() for pfr. should revert
// [x] mint() for pfr. should revert
// [x] redeem() for pfr. should revert
// [x] withdraw() for pfr. should revert
// [x] requestDeposit() for user. Gave up. should revert
// [x] requestDepositWithReferral() for user. Gave up. should revert
// [x] requestRedeem() for user. Gave up. should succeed
// [x] deposit() for user. Gave up. should succeed
// [x] mint() for user. Gave up. should succeed
// [x] redeem() for user. Gave up. should succeed
// [x] withdraw() for user. Gave up. should succeed
// [x] requestDeposit() for user. should revert
// [x] requestDepositWithReferral() for user. should revert
// [x] requestRedeem() for user. should succeed
// [x] deposit() for user. should succeed
// [x] mint() for user. should succeed
// [x] redeem() for user. should succeed
// [x] withdraw() for user. should succeed

contract TestSuperOperator is BaseTest {
    address protocolFeeReceiver;

    function setUp() public {
        setUpVault(0, 0, 0);
        protocolFeeReceiver = vault.protocolFeeReceiver();
        dealAndApproveAndWhitelist(user1.addr);
        dealAndApproveAndWhitelist(user2.addr);
        dealAndApproveAndWhitelist(user3.addr);
        dealAndApproveAndWhitelist(user4.addr);
        dealAndApproveAndWhitelist(user5.addr);
        dealAndApproveAndWhitelist(user6.addr);
        dealAndApproveAndWhitelist(protocolFeeReceiver);
    }

    function test_superOperator_forUser() public {
        requestDeposit(100 * 10 ** vault.underlyingDecimals(), user2.addr);
        updateAndSettle(0);
        vm.warp(block.timestamp + 1);

        vm.prank(user2.addr);
        vault.claimSharesAndRequestRedeem(50 * 10 ** decimals);
        requestDeposit(100 * 10 ** vault.underlyingDecimals(), user2.addr);
        updateAndSettle(100);

        _callAllFunctionsExpectSuccess(user2.addr, user2.addr);

        address operator = superOperator.addr;
        address controller = user2.addr;
        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.requestDeposit(100, controller, controller);

        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.requestDeposit(100, controller, controller, controller);
    }

    function test_superOperator_cannotMintWithZeroOwner() public {
        uint256 supplyBefore = vault.totalSupply();

        vm.prank(superOperator.addr);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSender.selector, address(0)));
        vault.requestRedeem(100 * 10 ** decimals, user2.addr, address(0));

        assertEq(vault.totalSupply(), supplyBefore);
    }

    function test_superOperator_forProtocolFeeReceiver() public {
        // Sanity check: protocolFeeReceiver is correctly wired from setup
        assertEq(protocolFeeReceiver, vault.protocolFeeReceiver());

        // When the controller is the protocolFeeReceiver, the super operator (safe)
        // must not be able to perform any of the privileged operations.
        _callAllFunctionsExpectRevert(protocolFeeReceiver, address(0), superOperator.addr);
    }

    function test_superOperator_cannotMoveSiloShares() public {
        requestDeposit(100 * 10 ** vault.underlyingDecimals(), user1.addr);
        updateAndSettle(0);
        vm.prank(user1.addr);
        vault.claimSharesAndRequestRedeem(50 * 10 ** decimals);
        address silo = vault.pendingSilo();

        vm.prank(superOperator.addr);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, superOperator.addr, 0, 1)
        );
        vault.transferFrom(silo, superOperator.addr, 1);
    }

    function test_superOperator_forPendingSilo() public {
        requestDeposit(100 * 10 ** vault.underlyingDecimals(), user1.addr);
        updateAndSettle(0);
        vm.prank(user1.addr);
        vault.claimSharesAndRequestRedeem(50 * 10 ** decimals);

        _callAllFunctionsExpectRevert(vault.pendingSilo(), address(0), superOperator.addr);
    }

    function test_superOperator_cannotRedeemSiloSharesWhenClosed() public {
        requestDeposit(100 * 10 ** vault.underlyingDecimals(), user1.addr);
        updateAndSettle(0);
        vm.prank(user1.addr);
        vault.claimSharesAndRequestRedeem(50 * 10 ** decimals);

        vm.prank(admin.addr);
        vault.initiateClosing();
        updateNewTotalAssets(vault.totalAssets());
        vm.warp(block.timestamp + 1 days);
        close();

        // close burned the pending shares; shares sent to the silo afterwards are still out of reach
        address silo = vault.pendingSilo();
        uint256 shares = 10 * 10 ** decimals;
        vm.prank(user1.addr);
        vault.transfer(silo, shares);

        vm.prank(superOperator.addr);
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, superOperator.addr, 0, shares)
        );
        vault.redeem(shares, superOperator.addr, silo);

        vm.prank(superOperator.addr);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientAllowance.selector);
        vault.withdraw(1, superOperator.addr, silo);
    }

    // since onlyOperator is called at the begining we can bulk test all functions that should revert
    function _callAllFunctionsExpectRevert(
        address controller,
        address referral,
        address operator
    ) public {
        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.requestDeposit(100, controller, controller);

        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.requestDeposit(100, controller, controller, referral);

        vm.prank(operator);
        // in the case of requestRedeem, if the msg.sender is not an operator, the contract will try to spend the
        // allowance of controller -> operator
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, operator, 0, 100));
        vault.requestRedeem(100, controller, controller);

        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.deposit(100, controller, controller);

        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.mint(100, controller, controller);

        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.redeem(100, controller, controller);

        vm.prank(operator);
        vm.expectRevert(ERC7540InvalidOperator.selector);
        vault.withdraw(100, controller, controller);
    }

    function _callAllFunctionsExpectSuccess(
        address operator,
        address controller
    ) public {
        vm.prank(operator);
        vault.redeem(1, controller, controller);

        vm.prank(operator);
        vault.withdraw(1, controller, controller);

        vm.prank(operator);
        vault.requestRedeem(1, controller, controller);

        vm.prank(operator);
        vault.deposit(1, controller, controller);

        vm.prank(operator);
        vault.mint(1, controller, controller);
    }
}
