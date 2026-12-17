// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {HookERC20, ITokenReceiver} from "./mocks/HookERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SettleMode} from "@src/v1.0.0/primitives/Enums.sol";

/// @notice Controller that, as `victim`'s operator, claims its redeem and opens a standby request for it when it
/// receives assets.
contract ReentrantController is ITokenReceiver {
    VaultHelper immutable vault;
    address victim;
    uint256 shares;

    constructor(
        VaultHelper _vault
    ) {
        vault = _vault;
    }

    /// @notice Arms the callback for one reentrant request.
    function arm(
        address _victim,
        uint256 _shares
    ) external {
        victim = _victim;
        shares = _shares;
    }

    function onTokenReceived() external {
        uint256 _shares = shares;
        if (_shares == 0) return;
        shares = 0;
        // a request only auto-claims for its own controller, so the operator claims first
        vault.redeem(vault.maxRedeem(victim), victim, victim);
        vault.requestRedeem(_shares, victim, victim);
    }
}

contract TestCherryPickReentrancy is BaseTest {
    uint40 constant STANDBY_REDEEM_ID = type(uint40).max - 1;

    function setUp() public {
        enableWhitelist = false;
        underlying = ERC20(address(new HookERC20()));
        underlyingIsNativeToken = false;
        setUpVault(0, 0, 0, 0, 100);
    }

    function test_partialPickPayment_reentrantRequestIsNotPaid() public {
        ReentrantController attacker = new ReentrantController(vault);
        // after the attacker in address order, so its pick is checked once the attacker has been paid;
        // in another address prefix, so the attacker is its operator, not its owner
        address victim = address(uint160(address(attacker)) + (1 << 16));
        dealAndApprove(address(attacker));
        dealAndApprove(victim);
        requestDeposit(assetBalance(address(attacker)), address(attacker));
        requestDeposit(assetBalance(victim), victim);
        updateAndSettle(0);
        deposit(vault.claimableDepositRequest(0, address(attacker)), address(attacker));
        deposit(vault.claimableDepositRequest(0, victim), victim);
        uint256 attackerShares = balance(address(attacker)) / 2;
        uint256 victimShares = balance(victim) / 2;

        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(true);
        vm.prank(address(attacker));
        vault.requestRedeem(attackerShares, address(attacker), address(attacker));
        vm.startPrank(victim);
        vault.requestRedeem(victimShares, victim, victim);
        vault.setOperator(address(attacker), true);
        vm.stopPrank();
        updateNewTotalAssets(vault.totalAssets());
        vm.warp(block.timestamp + 1 days);

        // paying the attacker's partial pick reenters and gives the fully picked victim a new standby request
        attacker.arm(victim, victimShares / 2);
        HookERC20(address(underlying)).setHooked(address(attacker));
        RedeemPick[] memory picks = new RedeemPick[](2);
        picks[0] = RedeemPick(address(attacker), attackerShares / 2);
        picks[1] = RedeemPick(victim, victimShares);
        dealAmountAndApprove(vault.safe(), vault.newTotalAssets());
        uint256 nta = vault.newTotalAssets();
        vm.prank(vault.safe());
        vault.settle(nta, SettleMode.Redeem, new DepositPick[](0), picks);

        // the victim's full pick is paid once, by the reentrant claim, and never as a partial pick
        uint40 epochId = uint40(vault.redeemEpochId() - 2);
        uint256 fee = FeeLib.computeFee(victimShares, uint16(vault.exitRate()));
        assertEq(assetBalance(victim), vault.convertToAssets(victimShares - fee, epochId));
        assertEq(vault.pendingRedeemRequest(STANDBY_REDEEM_ID, victim), victimShares / 2);
        assertEq(vault.pendingRedeemRequest(STANDBY_REDEEM_ID, address(attacker)), attackerShares - attackerShares / 2);
    }
}
