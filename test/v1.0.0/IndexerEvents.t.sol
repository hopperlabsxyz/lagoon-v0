// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {SyncMode} from "@src/v1.0.0/primitives/Enums.sol";
import {RequestsFrozen, SyncRedeemTotalAssets} from "@src/v1.0.0/primitives/Events.sol";
import {Rates} from "@src/v1.0.0/primitives/Struct.sol";

/// @notice Events an indexer needs to follow the vault state without reading other contracts or replaying roundings.
contract TestIndexerEvents is BaseTest {
    uint16 haircutRate = 200; // 2 %

    function setUp() public {
        setUpVault(0, 0, 0, 0, 0);
        dealAndApproveAndWhitelist(user1.addr);
    }

    // ******************** RequestsFrozen ******************** //

    function test_requestsFrozen_noPendingRequest_emitsUnchangedEpochs() public {
        uint40 depositEpochId = vault.depositEpochId();
        uint40 redeemEpochId = vault.redeemEpochId();

        vm.expectEmit(address(vault));
        emit RequestsFrozen(depositEpochId, redeemEpochId);
        updateNewTotalAssets(0);

        assertEq(vault.depositEpochId(), depositEpochId);
        assertEq(vault.redeemEpochId(), redeemEpochId);
    }

    function test_requestsFrozen_pendingDeposit_emitsNextDepositEpoch() public {
        uint40 depositEpochId = vault.depositEpochId();
        uint40 redeemEpochId = vault.redeemEpochId();
        requestDeposit(assetBalance(user1.addr), user1.addr, user1.addr);

        vm.expectEmit(address(vault));
        emit RequestsFrozen(depositEpochId + 2, redeemEpochId);
        updateNewTotalAssets(0);

        assertEq(vault.depositEpochId(), depositEpochId + 2);
    }

    function test_requestsFrozen_pendingRedeem_emitsNextRedeemEpoch() public {
        uint256 amount = assetBalance(user1.addr);
        requestDeposit(amount, user1.addr, user1.addr);
        updateAndSettle(0);
        deposit(amount, user1.addr);
        requestRedeem(vault.balanceOf(user1.addr), user1.addr, user1.addr);

        uint40 depositEpochId = vault.depositEpochId();
        uint40 redeemEpochId = vault.redeemEpochId();

        vm.expectEmit(address(vault));
        emit RequestsFrozen(depositEpochId, redeemEpochId + 2);
        updateNewTotalAssets(vault.totalAssets());
    }

    // ******************** SyncRedeemTotalAssets ******************** //

    function test_syncRedeem_emitsAssetsWithoutHaircut_withHaircut() public {
        _enableSyncWithHaircut(haircutRate);
        uint256 shares = _syncDeposit();
        uint256 totalAssetsBefore = vault.totalAssets();

        vm.recordLogs();
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);
        uint256 emitted = _syncRedeemTotalAssets(vm.getRecordedLogs());

        assertEq(emitted, totalAssetsBefore - vault.totalAssets(), "event differs from the total assets removed");
        assertGt(emitted, assets, "the haircut stays in total assets");
    }

    function test_syncRedeem_emitsAssetsWithoutHaircut_withoutHaircut() public {
        _enableSyncWithHaircut(0);
        uint256 shares = _syncDeposit();
        uint256 totalAssetsBefore = vault.totalAssets();

        vm.recordLogs();
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);
        uint256 emitted = _syncRedeemTotalAssets(vm.getRecordedLogs());

        assertEq(emitted, totalAssetsBefore - vault.totalAssets(), "event differs from the total assets removed");
        assertEq(emitted, assets, "without haircut the assets paid are the assets removed");
    }

    // ******************** helpers ******************** //

    function _enableSyncWithHaircut(
        uint16 rate
    ) internal {
        Rates memory newRates =
            Rates({managementRate: 0, performanceRate: 0, entryRate: 0, exitRate: 0, haircutRate: rate});
        vm.prank(vault.owner());
        vault.updateRates(newRates);
        vm.warp(block.timestamp + 1 days); // wait for the rates cooldown

        vm.prank(vault.safe());
        vault.updateTotalAssetsLifespan(1000);
        updateAndSettle(0);
        vm.prank(vault.safe());
        vault.setSyncMode(SyncMode.Both);
    }

    function _syncDeposit() internal returns (uint256 shares) {
        uint256 amount = assetBalance(user1.addr);
        vm.prank(user1.addr);
        shares = vault.syncDeposit(amount, user1.addr, address(0));
    }

    function _syncRedeemTotalAssets(
        Vm.Log[] memory logs
    ) internal view returns (uint256) {
        uint256 found;
        uint256 value;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(vault) && logs[i].topics[0] == SyncRedeemTotalAssets.selector) {
                value = abi.decode(logs[i].data, (uint256));
                found++;
            }
        }
        assertEq(found, 1, "SyncRedeemTotalAssets must be emitted once");
        return value;
    }
}
