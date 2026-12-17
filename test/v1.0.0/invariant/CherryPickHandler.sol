// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "../VaultHelper.sol";
import "forge-std/Test.sol";

import {SettleMode} from "@src/v1.0.0/primitives/Enums.sol";

/// @notice Turns fuzzer inputs into valid cherry-pick calls on the vault; calls that legitimately revert are skipped.
contract CherryPickHandler is Test {
    uint40 constant STANDBY_REDEEM_ID = type(uint40).max - 1;
    uint40 constant STANDBY_DEPOSIT_ID = type(uint40).max;

    VaultHelper immutable vault;
    address immutable superOperator;
    address[] actors;

    constructor(
        VaultHelper _vault,
        address _superOperator,
        address[] memory _actors
    ) {
        vault = _vault;
        superOperator = _superOperator;
        actors = _actors;
    }

    function requestRedeem(
        uint256 actorSeed,
        uint256 shares
    ) external {
        address actor = actors[actorSeed % actors.length];
        uint256 balance = vault.balanceOf(actor);
        if (balance == 0) return;
        shares = _bound(shares, 1, balance);
        vm.prank(actor);
        try vault.requestRedeem(shares, actor, actor) {} catch {}
    }

    function requestDeposit(
        uint256 actorSeed,
        uint256 assets
    ) external {
        address actor = actors[actorSeed % actors.length];
        assets = _bound(assets, 1, 1e24);
        deal(vault.asset(), actor, assets);
        vm.prank(actor);
        try vault.requestDeposit(assets, actor, actor) {} catch {}
    }

    function claimDeposit(
        uint256 actorSeed
    ) external {
        address actor = actors[actorSeed % actors.length];
        uint256 claimable = vault.claimableDepositRequest(0, actor);
        if (claimable == 0) return;
        // not skipped on revert: a settled request must always be claimable
        vm.prank(actor);
        vault.deposit(claimable, actor, actor);
    }

    function cancel(
        uint256 actorSeed,
        bool asSuperOperator
    ) external {
        address actor = actors[actorSeed % actors.length];
        vm.prank(asSuperOperator ? superOperator : actor);
        try vault.cancelRequestRedeem(actor) {} catch {}
    }

    function cancelDeposit(
        uint256 actorSeed,
        bool asSuperOperator
    ) external {
        address actor = actors[actorSeed % actors.length];
        vm.prank(asSuperOperator ? superOperator : actor);
        try vault.cancelRequestDeposit(actor) {} catch {}
    }

    function setMode(
        bool enabled
    ) external {
        vm.prank(vault.safe());
        vault.setRedeemCherryPickMode(enabled);
    }

    function setDepositMode(
        bool enabled
    ) external {
        vm.prank(vault.safe());
        vault.setDepositCherryPickMode(enabled);
    }

    function propose() external {
        uint256 totalAssets = vault.totalAssets();
        vm.prank(vault.valuationManager());
        vault.updateNewTotalAssets(totalAssets);
        vm.warp(block.timestamp + 1 days);
    }

    function settle(
        uint256 modeSeed,
        uint256 pickSeed
    ) external {
        SettleMode mode = SettleMode(modeSeed % 4);
        RedeemPick[] memory picks;
        DepositPick[] memory depositPicks;
        if (mode == SettleMode.Redeem || mode == SettleMode.Both) picks = _picks(pickSeed);
        if (mode == SettleMode.Deposit || mode == SettleMode.Both) depositPicks = _depositPicks(pickSeed);

        address safe = vault.safe();
        deal(vault.asset(), safe, 1e36);
        uint256 newTotalAssets = vault.newTotalAssets();
        vm.prank(safe);
        try vault.settle(newTotalAssets, mode, depositPicks, picks) {} catch {}
    }

    /// @dev Picks a subset of the actors holding a standby request, each for 1 up to its whole request.
    function _picks(
        uint256 seed
    ) internal view returns (RedeemPick[] memory picks) {
        picks = new RedeemPick[](actors.length);
        uint256 count;
        for (uint256 i; i < actors.length; i++) {
            uint256 standby = vault.pendingRedeemRequest(STANDBY_REDEEM_ID, actors[i]);
            if (standby == 0 || (seed >> i) & 1 == 0) continue;
            picks[count++] = RedeemPick(actors[i], _bound(uint256(keccak256(abi.encode(seed, i))), 1, standby));
        }
        assembly {
            mstore(picks, count)
        }
    }

    /// @dev Same as `_picks`, on the deposit standby pool.
    function _depositPicks(
        uint256 seed
    ) internal view returns (DepositPick[] memory picks) {
        picks = new DepositPick[](actors.length);
        uint256 count;
        for (uint256 i; i < actors.length; i++) {
            uint256 standby = vault.pendingDepositRequest(STANDBY_DEPOSIT_ID, actors[i]);
            if (standby == 0 || (seed >> (i + 8)) & 1 == 0) continue;
            picks[count++] = DepositPick(actors[i], _bound(uint256(keccak256(abi.encode(seed, i + 8))), 1, standby));
        }
        assembly {
            mstore(picks, count)
        }
    }
}
