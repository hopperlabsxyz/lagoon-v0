// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "../VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "../Base.sol";
import {CherryPickHandler} from "./CherryPickHandler.sol";

/// forge-config: default.invariant.runs = 64
/// forge-config: default.invariant.depth = 32
/// forge-config: default.invariant.fail-on-revert = true
contract TestCherryPickInvariant is BaseTest {
    uint40 constant STANDBY_REDEEM_ID = type(uint40).max - 1;
    uint40 constant STANDBY_DEPOSIT_ID = type(uint40).max;

    CherryPickHandler handler;
    address[] actors;

    function setUp() public {
        enableWhitelist = false;
        _useMockUnderlying(18);
        setUpVault(0, 0, 0, 0, 100);

        address[3] memory users = [user1.addr, user2.addr, user3.addr];
        for (uint256 i; i < users.length; i++) {
            dealAndApprove(users[i]);
            requestDeposit(assetBalance(users[i]), users[i]);
        }
        updateAndSettle(0);
        for (uint256 i; i < users.length; i++) {
            deposit(vault.claimableDepositRequest(0, users[i]), users[i]);
        }
        // picks must be passed in ascending address order
        for (uint256 i; i < users.length; i++) {
            for (uint256 j = i + 1; j < users.length; j++) {
                if (users[j] < users[i]) (users[i], users[j]) = (users[j], users[i]);
            }
            actors.push(users[i]);
        }

        vm.prank(vault.safe());
        IERC20(vault.asset()).approve(address(vault), type(uint256).max);
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(true);
        vm.prank(vault.safe());
        vault.setDepositCherryPickMode(true);

        handler = new CherryPickHandler(vault, superOperator.addr, actors);
        targetContract(address(handler));
        // the handler picks its actors itself; a random sender would cost one RPC lookup on forked runs
        targetSender(address(this));
    }

    /// @dev Standby shares sit in the silo, so a valuation proposal never underflows on silo - standbyShares.
    function invariant_siloCoversStandby() public view {
        assertGe(vault.balanceOf(vault.pendingSilo()), vault.standbyShares());
    }

    function invariant_standbyCounterMatchesEntries() public view {
        uint256 sum;
        for (uint256 i; i < actors.length; i++) {
            sum += vault.pendingRedeemRequest(STANDBY_REDEEM_ID, actors[i]);
        }
        assertEq(sum, vault.standbyShares());
    }

    /// @dev A standby amount is always the controller's current request, never left behind a regular one.
    function invariant_oneRequestPerController() public view {
        for (uint256 i; i < actors.length; i++) {
            if (vault.pendingRedeemRequest(STANDBY_REDEEM_ID, actors[i]) != 0) {
                assertEq(vault.lastRedeemRequestId(actors[i]), STANDBY_REDEEM_ID);
            }
        }
    }

    /// @dev The batch waiting to be settled never counts standby shares, so settling never burns them.
    function invariant_batchFitsInSilo() public view {
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 batch = vault.pendingRedeem(uint40(vault.redeemSettleId()));
        assertLe(batch, vault.balanceOf(vault.pendingSilo()) - vault.standbyShares());
    }

    /// @dev Standby assets sit in the silo, so a valuation proposal never underflows on silo - standbyAssets.
    function invariant_siloCoversStandbyAssets() public view {
        assertGe(assetBalance(vault.pendingSilo()), vault.standbyAssets());
    }

    function invariant_standbyAssetsCounterMatchesEntries() public view {
        uint256 sum;
        for (uint256 i; i < actors.length; i++) {
            sum += vault.pendingDepositRequest(STANDBY_DEPOSIT_ID, actors[i]);
        }
        assertEq(sum, vault.standbyAssets());
    }

    /// @dev A standby amount is always the controller's current request, never left behind a regular one.
    function invariant_oneDepositRequestPerController() public view {
        for (uint256 i; i < actors.length; i++) {
            if (vault.pendingDepositRequest(STANDBY_DEPOSIT_ID, actors[i]) != 0) {
                assertEq(vault.lastDepositRequestId(actors[i]), STANDBY_DEPOSIT_ID);
            }
        }
    }

    /// @dev The batch waiting to be settled never counts standby assets, so settling never moves them.
    function invariant_depositBatchFitsInSilo() public view {
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 batch = vault.pendingDeposit(uint40(vault.depositSettleId()));
        assertLe(batch, assetBalance(vault.pendingSilo()) - vault.standbyAssets());
    }
}
