// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Redeem flows on a vault whose asset is mainnet BNB, which reverts on zero-amount transfers.
contract TestZeroTransferRevertingAsset is BaseTest {
    address constant BNB = 0xB8c77482e45F1F44dE1745F52C74426C631bDD52;

    function setUp() public {
        if (block.chainid != 1) return;
        underlying = ERC20(BNB);
        underlyingIsNativeToken = false;
        enableWhitelist = false;
        setUpVault(0, 0, 0);
        dealAndApprove(user1.addr);
        dealAndApprove(user2.addr);
        uint256 balance = assetBalance(user1.addr);
        requestDeposit(balance, user1.addr);
        requestDeposit(balance, user2.addr);
        updateAndSettle(0);
        vm.warp(block.timestamp + 1);
        deposit(balance, user1.addr);
        deposit(balance, user2.addr);
    }

    function test_bnb_revertsOnZeroTransfer() public {
        if (block.chainid != 1) return;
        dealAsset(user3.addr, 1e18);
        vm.startPrank(user3.addr);
        (bool ok,) = BNB.call(abi.encodeCall(IERC20.transfer, (user2.addr, 0)));
        assertFalse(ok, "BNB should revert on a zero transfer");
        (ok,) = BNB.call(abi.encodeCall(IERC20.transfer, (user2.addr, 1)));
        assertTrue(ok, "BNB should accept a non-zero transfer");
        vm.stopPrank();
    }

    function test_claimZeroAssetRedeem_inNonZeroBatch() public {
        if (block.chainid != 1) return;
        requestRedeem(1, user1.addr);
        requestRedeem(balance(user2.addr), user2.addr);
        updateAndSettle(vault.totalAssets() / 2);
        assertEq(vault.maxWithdraw(user1.addr), 0, "dust should be worth 0 assets");

        vm.prank(user1.addr);
        vault.redeem(1, user1.addr, user1.addr);
        requestRedeem(1, user1.addr);
    }

    function test_settleZeroValueBatch_thenClaimAndRequestAgain() public {
        if (block.chainid != 1) return;
        requestRedeem(1, user1.addr);
        // updateAndSettle asserts the redeem batch was settled
        updateAndSettle(vault.totalAssets() / 2);
        assertEq(vault.maxWithdraw(user1.addr), 0, "dust should be worth 0 assets");

        requestRedeem(1, user1.addr);
        assertEq(vault.claimableRedeemRequest(0, user1.addr), 0, "dust request should be claimed");
    }
}
