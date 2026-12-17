// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";
import "forge-std/Test.sol";

import {BaseTest} from "./Base.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockERC4626} from "./mocks/MockERC4626.sol";
import {IERC20, SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SyncMode} from "@src/v1.0.0/primitives/Enums.sol";
import {Rates} from "@src/v1.0.0/primitives/Struct.sol";

abstract contract SyncRedeemUnwindBase is BaseTest {
    using SafeERC20 for IERC20;

    MockERC4626 buffer;
    IERC20 asset;

    uint256 deposited;
    uint256 userShares;

    function _setUp(
        uint16 exitRate
    ) internal {
        setUpVault(0, 0, 0, 0, exitRate);
        dealAndApproveAndWhitelist(user1.addr);
        dealAndApproveAndWhitelist(user2.addr);

        vm.prank(vault.safe());
        vault.updateTotalAssetsLifespan(1000);
        updateAndSettle(0);
        vm.warp(block.timestamp + 1);

        asset = IERC20(vault.asset());
        buffer = new MockERC4626(asset);
        vm.label(address(buffer), "buffer");

        // user1 deposits everything: the assets sit idle in the safe
        deposited = assetBalance(user1.addr);
        vm.prank(user1.addr);
        userShares = vault.syncDeposit(deposited, user1.addr, address(0));

        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(buffer));
    }

    /// @dev The safe deposits `amount` into the buffer and approves the vault on its shares.
    function _supplyBuffer(
        uint256 amount
    ) internal {
        vm.startPrank(safe.addr);
        asset.forceApprove(address(buffer), amount);
        buffer.deposit(amount, safe.addr);
        buffer.approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev The safe moves `idle + inBuffer` assets to a dedicated liquidity account, which keeps `idle` as is,
    /// deposits `inBuffer` into the buffer, and approves the vault on both the asset and the buffer shares.
    function _useLiquidityAccount(
        uint256 idle,
        uint256 inBuffer
    ) internal returns (address account) {
        account = makeAddr("liquidityAccount");

        vm.startPrank(safe.addr);
        asset.safeTransfer(account, idle + inBuffer);
        vault.setLiquidityAccount(account);
        vm.stopPrank();

        vm.startPrank(account);
        asset.forceApprove(address(vault), type(uint256).max);
        asset.forceApprove(address(buffer), inBuffer);
        if (inBuffer > 0) buffer.deposit(inBuffer, account);
        buffer.approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    function _pricePerShare() internal view returns (uint256) {
        return vault.convertToAssets(10 ** vault.decimals());
    }
}

contract TestSyncRedeemUnwind is SyncRedeemUnwindBase {
    using Math for uint256;
    using SafeERC20 for IERC20;

    function setUp() public {
        _setUp(0);
    }

    // ********************* configuration ********************* //

    function test_setLiquidityBuffer_onlySafe() public {
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, safe.addr));
        vm.prank(admin.addr);
        vault.setLiquidityBuffer(address(buffer));

        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, safe.addr));
        vm.prank(user1.addr);
        vault.setLiquidityBuffer(address(0));
    }

    function test_setLiquidityBuffer_updatesAndEmits() public {
        MockERC4626 other = new MockERC4626(asset);
        assertEq(vault.liquidityBuffer(), address(buffer));

        vm.expectEmit(true, true, true, true);
        emit LiquidityBufferUpdated(address(buffer), address(other));
        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(other));

        assertEq(vault.liquidityBuffer(), address(other));
    }

    function test_setLiquidityBuffer_zeroDisables() public {
        vm.expectEmit(true, true, true, true);
        emit LiquidityBufferUpdated(address(buffer), address(0));
        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(0));

        assertEq(vault.liquidityBuffer(), address(0));
    }

    function test_setLiquidityBuffer_revertsOnAnotherAsset() public {
        MockERC4626 other = new MockERC4626(IERC20(address(new MockERC20("Other", "OTH", 18))));

        vm.expectRevert(abi.encodeWithSelector(InvalidLiquidityBuffer.selector, address(other)));
        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(other));
    }

    function test_setLiquidityBuffer_revertsOnTheVaultItself() public {
        vm.expectRevert(abi.encodeWithSelector(InvalidLiquidityBuffer.selector, address(vault)));
        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(vault));
    }

    function test_setLiquidityBuffer_revertsOnNonERC4626() public {
        vm.expectRevert();
        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(asset));
    }

    function test_liquidityAccount_defaultsToTheSafe() public view {
        assertEq(vault.liquidityAccount(), safe.addr);
    }

    function test_setLiquidityAccount_onlySafe() public {
        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, safe.addr));
        vm.prank(admin.addr);
        vault.setLiquidityAccount(user2.addr);

        vm.expectRevert(abi.encodeWithSelector(OnlySafe.selector, safe.addr));
        vm.prank(user1.addr);
        vault.setLiquidityAccount(user2.addr);
    }

    function test_setLiquidityAccount_updatesAndEmits() public {
        address account = makeAddr("liquidityAccount");

        vm.expectEmit(true, true, true, true);
        emit LiquidityAccountUpdated(address(0), account);
        vm.prank(safe.addr);
        vault.setLiquidityAccount(account);

        assertEq(vault.liquidityAccount(), account);
    }

    function test_setLiquidityAccount_zeroRestoresTheSafe() public {
        address account = makeAddr("liquidityAccount");
        vm.prank(safe.addr);
        vault.setLiquidityAccount(account);

        vm.expectEmit(true, true, true, true);
        emit LiquidityAccountUpdated(account, address(0));
        vm.prank(safe.addr);
        vault.setLiquidityAccount(address(0));

        assertEq(vault.liquidityAccount(), safe.addr);
    }

    function test_setLiquidityAccount_revertsOnTheVaultItself() public {
        vm.expectRevert(abi.encodeWithSelector(InvalidLiquidityAccount.selector, address(vault)));
        vm.prank(safe.addr);
        vault.setLiquidityAccount(address(vault));
    }

    function test_setLiquidityAccount_revertsOnThePendingSilo() public {
        address silo = vault.pendingSilo();

        vm.expectRevert(abi.encodeWithSelector(InvalidLiquidityAccount.selector, silo));
        vm.prank(safe.addr);
        vault.setLiquidityAccount(silo);
    }

    function test_setLiquidityAccount_revertsOnTheLiquidityBuffer() public {
        vm.expectRevert(abi.encodeWithSelector(InvalidLiquidityAccount.selector, address(buffer)));
        vm.prank(safe.addr);
        vault.setLiquidityAccount(address(buffer));
    }

    function test_setLiquidityBuffer_revertsOnTheLiquidityAccount() public {
        MockERC4626 other = new MockERC4626(asset);
        vm.startPrank(safe.addr);
        vault.setLiquidityAccount(address(other));

        vm.expectRevert(abi.encodeWithSelector(InvalidLiquidityBuffer.selector, address(other)));
        vault.setLiquidityBuffer(address(other));
        vm.stopPrank();
    }

    function test_syncRedeem_neverPaidFromThePendingSilo() public {
        address silo = vault.pendingSilo();
        uint256 pending = assetBalance(user2.addr) / 2;
        vm.prank(user2.addr);
        vault.requestDeposit(pending, user2.addr, user2.addr);

        _useLiquidityAccount(0, 0);

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 100, user1.addr, 0);

        assertEq(assetBalance(silo), pending, "pending deposits must not be touched");
    }

    // ********************* sync redeem ********************* //

    function test_syncRedeem_idleEnough_bufferUntouched() public {
        _supplyBuffer(deposited / 2);
        uint256 bufferSharesBefore = buffer.balanceOf(safe.addr);

        uint256 shares = userShares / 4;
        uint256 expected = vault.previewSyncRedeem(shares);

        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);

        assertEq(assets, expected);
        assertEq(assetBalance(user1.addr), expected);
        assertEq(buffer.balanceOf(safe.addr), bufferSharesBefore, "buffer must not be touched");
        assertEq(assetBalance(safe.addr), deposited / 2 - expected);
    }

    function test_syncRedeem_unwindsOnlyTheMissingPart() public {
        // 25% idle, 75% in the buffer
        _supplyBuffer(deposited * 3 / 4);
        uint256 idle = assetBalance(safe.addr);

        // someone else's buffer position, even approved to the vault, must not be touched
        uint256 thirdPartyAssets = 10 * 10 ** vault.underlyingDecimals();
        vm.startPrank(user2.addr);
        asset.forceApprove(address(buffer), thirdPartyAssets);
        buffer.deposit(thirdPartyAssets, user2.addr);
        buffer.approve(address(vault), type(uint256).max);
        vm.stopPrank();
        uint256 thirdPartyShares = buffer.balanceOf(user2.addr);

        uint256 shares = userShares / 2;
        uint256 expected = vault.previewSyncRedeem(shares);
        uint256 missing = expected - idle;
        uint256 totalAssetsBefore = vault.totalAssets();
        uint256 ppsBefore = _pricePerShare();
        uint256 bufferAssetsBefore = buffer.maxWithdraw(safe.addr);

        vm.expectEmit(true, true, true, true);
        emit PositionUnwound(address(buffer), safe.addr, missing, buffer.previewWithdraw(missing));
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);

        assertEq(assets, expected, "assets != preview");
        assertEq(assetBalance(user1.addr), expected, "user not paid");
        assertEq(assetBalance(safe.addr), 0, "exactly the missing part is unwound");
        assertEq(buffer.maxWithdraw(safe.addr), bufferAssetsBefore - missing, "buffer position");
        assertEq(buffer.balanceOf(user2.addr), thirdPartyShares, "third party position touched");
        assertEq(vault.totalAssets(), totalAssetsBefore - expected, "totalAssets");
        assertEq(_pricePerShare(), ppsBefore, "price per share moved");
        assertEq(assetBalance(address(vault)), 0, "the vault never holds the assets");
        assertEq(buffer.balanceOf(address(vault)), 0, "the vault never holds the position");
    }

    function test_syncRedeem_fullyFromBuffer() public {
        _supplyBuffer(deposited);
        assertEq(assetBalance(safe.addr), 0);

        uint256 expected = vault.previewSyncRedeem(userShares);

        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(userShares, user2.addr, 0);

        assertEq(assets, expected);
        assertEq(assetBalance(user2.addr) - 100_000 * 10 ** vault.underlyingDecimals(), expected, "receiver not paid");
        assertEq(vault.balanceOf(user1.addr), 0);
        assertEq(vault.totalAssets(), 0);
    }

    function test_syncRedeem_minimumAssetsStillEnforced() public {
        _supplyBuffer(deposited);
        uint256 expected = vault.previewSyncRedeem(userShares);

        vm.expectRevert(abi.encodeWithSelector(BelowMinimumAssets.selector, expected, expected + 1));
        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, expected + 1);
    }

    function test_syncRedeem_withoutBuffer_revertsWhenSafeIsShort() public {
        _supplyBuffer(deposited);
        vm.prank(safe.addr);
        vault.setLiquidityBuffer(address(0));

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);
    }

    function test_syncRedeem_revertsWhenBufferAndIdleAreNotEnough() public {
        _supplyBuffer(deposited / 2);
        // the safe invests the rest elsewhere: idle = 0, buffer = half
        vm.prank(safe.addr);
        asset.safeTransfer(address(0xdead), deposited - deposited / 2);

        uint256 sharesBefore = vault.balanceOf(user1.addr);
        uint256 bufferSharesBefore = buffer.balanceOf(safe.addr);

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);

        // the whole call is reverted: nothing is burned, nothing is unwound
        assertEq(vault.balanceOf(user1.addr), sharesBefore);
        assertEq(buffer.balanceOf(safe.addr), bufferSharesBefore);

        // what the buffer can pay is still redeemable
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(userShares / 2, user1.addr, 0);
        assertEq(assetBalance(user1.addr), assets);
    }

    function test_syncRedeem_revertsWithoutAllowanceOnBufferShares() public {
        _supplyBuffer(deposited);
        vm.prank(safe.addr);
        buffer.approve(address(vault), 0);

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);
    }

    function test_syncRedeem_allowanceOnBufferSharesBoundsTheUnwind() public {
        _supplyBuffer(deposited);
        // the safe only lets the vault unwind a quarter of its position
        uint256 allowed = buffer.balanceOf(safe.addr) / 4;
        vm.prank(safe.addr);
        buffer.approve(address(vault), allowed);

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 2, user1.addr, 0);

        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 4, user1.addr, 0);
        assertEq(buffer.allowance(safe.addr, address(vault)), 0);
    }

    function test_syncRedeem_bufferShortOfLiquidity() public {
        _supplyBuffer(deposited / 2);
        uint256 idle = assetBalance(safe.addr);
        // the buffer can only give back 10 assets
        buffer.setWithdrawCap(10);

        // idle + 10 is payable: the buffer can give the missing part
        uint256 shares = vault.convertToShares(idle + 10);
        uint256 expected = vault.previewSyncRedeem(shares);
        assertLe(expected, idle + 10);
        assertGt(expected, idle);
        vm.prank(user1.addr);
        vault.syncRedeem(shares, user1.addr, 0);
        assertEq(assetBalance(user1.addr), expected);

        // nothing left: the next redeem cannot be paid
        buffer.setWithdrawCap(0);
        uint256 remaining = vault.balanceOf(user1.addr);
        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(remaining, user1.addr, 0);
    }

    function test_syncRedeem_bufferWithYield() public {
        _supplyBuffer(deposited);
        // the buffer earned 10%: its shares are worth more than 1 asset
        vm.prank(user2.addr);
        asset.safeTransfer(address(buffer), deposited / 10);

        uint256 bufferSharesBefore = buffer.balanceOf(safe.addr);
        uint256 expected = vault.previewSyncRedeem(userShares);
        uint256 burned = buffer.previewWithdraw(expected);

        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);

        assertEq(assetBalance(user1.addr), expected);
        assertEq(assetBalance(safe.addr), 0, "exact withdrawal");
        assertEq(buffer.balanceOf(safe.addr), bufferSharesBefore - burned);
        assertLt(burned, bufferSharesBefore * 92 / 100, "fewer shares are needed once they are worth more");
        assertGt(buffer.maxWithdraw(safe.addr), deposited / 11, "the yield stays in the position");
    }

    function test_syncRedeem_whenPaused_noUnwind() public {
        _supplyBuffer(deposited);
        uint256 bufferSharesBefore = buffer.balanceOf(safe.addr);
        vm.prank(admin.addr);
        vault.pause();

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);
        assertEq(buffer.balanceOf(safe.addr), bufferSharesBefore);
    }

    function test_syncRedeem_syncModeOff_noUnwind() public {
        _supplyBuffer(deposited);
        vm.prank(safe.addr);
        vault.setSyncMode(SyncMode.SyncDeposit);

        vm.expectRevert(SyncOperationNotAllowed.selector);
        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);
    }

    function test_syncRedeem_notAllowedUser_cannotTriggerUnwind() public {
        _supplyBuffer(deposited);
        vm.prank(user1.addr);
        vault.transfer(user3.addr, 0); // user3 is not whitelisted

        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, user3.addr));
        vm.prank(user3.addr);
        vault.syncRedeem(1, user3.addr, 0);
    }

    // ********************* reentrancy ********************* //

    /// @dev The buffer re-enters syncRedeem during the unwind: the nested redeem gets the same price.
    function test_syncRedeem_reentrancyFromBuffer_gainsNothing() public {
        _supplyBuffer(deposited);

        // the buffer contract is itself a (whitelisted) shareholder of the vault
        whitelist(address(buffer));
        uint256 attackerShares = userShares / 10;
        vm.prank(user1.addr);
        vault.transfer(address(buffer), attackerShares);

        uint256 ppsBefore = _pricePerShare();
        uint256 expectedAttacker = vault.previewSyncRedeem(attackerShares);
        uint256 shares = userShares / 2;
        uint256 expectedUser = vault.previewSyncRedeem(shares);
        uint256 totalAssetsBefore = vault.totalAssets();

        whitelist(address(0xa77ac3e5));
        buffer.onWithdraw(address(vault), abi.encodeCall(vault.syncRedeem, (attackerShares, address(0xa77ac3e5), 0)));

        vm.prank(user1.addr);
        vault.syncRedeem(shares, user1.addr, 0);

        assertTrue(buffer.hookSucceeded(), "nested redeem should go through");
        uint256 paidToAttacker = assetBalance(address(0xa77ac3e5));
        // each redeem is rounded down on its own, hence the 1 wei tolerance
        assertApproxEqAbs(paidToAttacker, expectedAttacker, 1, "attacker paid at another price");
        assertLe(paidToAttacker, expectedAttacker, "attacker gained from re-entering");
        assertEq(assetBalance(user1.addr), expectedUser, "user paid at another price");
        assertEq(vault.totalAssets(), totalAssetsBefore - expectedUser - paidToAttacker, "totalAssets");
        assertGe(_pricePerShare(), ppsBefore, "remaining holders diluted");
        assertEq(assetBalance(safe.addr), 0);
    }

    /// @dev The buffer cannot use the unwind to reconfigure the vault.
    function test_syncRedeem_reentrancyFromBuffer_cannotReconfigure() public {
        _supplyBuffer(deposited);
        buffer.onWithdraw(address(vault), abi.encodeCall(vault.setLiquidityBuffer, (address(0))));

        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);

        assertFalse(buffer.hookSucceeded());
        assertEq(bytes4(buffer.hookResult()), OnlySafe.selector);
        assertEq(vault.liquidityBuffer(), address(buffer));
    }

    // ********************* liquidity account ********************* //

    /// @dev With a dedicated account, the redeem is paid from it and the safe is left alone.
    function test_syncRedeem_liquidityAccount_paysInsteadOfTheSafe() public {
        address account = _useLiquidityAccount(deposited / 2, 0);
        uint256 safeBefore = assetBalance(safe.addr);

        uint256 shares = userShares / 4;
        uint256 expected = vault.previewSyncRedeem(shares);
        uint256 totalAssetsBefore = vault.totalAssets();

        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);

        assertEq(assets, expected);
        assertEq(assetBalance(user1.addr), expected, "user not paid");
        assertEq(assetBalance(account), deposited / 2 - expected, "paid from the liquidity account");
        assertEq(assetBalance(safe.addr), safeBefore, "the safe must not be touched");
        assertEq(vault.totalAssets(), totalAssetsBefore - expected, "totalAssets");
    }

    /// @dev The unwind takes the buffer position of the liquidity account, never the safe's own position.
    function test_syncRedeem_liquidityAccount_unwindsItsOwnBufferPosition() public {
        // the safe keeps a quarter in the buffer for itself, approved to the vault
        _supplyBuffer(deposited / 4);
        uint256 safeBufferShares = buffer.balanceOf(safe.addr);
        // the liquidity account gets half: an eighth idle, the rest in the buffer
        address account = _useLiquidityAccount(deposited / 8, deposited * 3 / 8);
        uint256 safeBefore = assetBalance(safe.addr);
        uint256 accountBufferBefore = buffer.maxWithdraw(account);

        uint256 shares = userShares / 4;
        uint256 expected = vault.previewSyncRedeem(shares);
        uint256 missing = expected - deposited / 8;

        vm.expectEmit(true, true, true, true);
        emit PositionUnwound(address(buffer), account, missing, buffer.previewWithdraw(missing));
        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);

        assertEq(assets, expected);
        assertEq(assetBalance(user1.addr), expected, "user not paid");
        assertEq(assetBalance(account), 0, "exactly the missing part is unwound");
        assertEq(buffer.maxWithdraw(account), accountBufferBefore - missing, "account buffer position");
        assertEq(buffer.balanceOf(safe.addr), safeBufferShares, "the safe's buffer position must not be touched");
        assertEq(assetBalance(safe.addr), safeBefore, "the safe must not be touched");
        assertEq(assetBalance(address(vault)), 0, "the vault never holds the assets");
        assertEq(buffer.balanceOf(address(vault)), 0, "the vault never holds the position");
    }

    /// @dev What the safe holds, idle or in the buffer, is out of reach: only the liquidity account pays.
    function test_syncRedeem_liquidityAccount_isolatesTheSafe() public {
        // plenty in the safe, idle and in the buffer, all approved to the vault
        _supplyBuffer(deposited / 4);
        address account = _useLiquidityAccount(deposited / 8, deposited / 8);

        // the account holds a quarter of the assets: half of the shares cannot be paid
        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 2, user1.addr, 0);

        // a quarter can, and empties the account
        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 4, user1.addr, 0);
        assertEq(assetBalance(account), 0);
        assertEq(buffer.maxWithdraw(account), 0);
    }

    function test_syncRedeem_liquidityAccount_revertsWithoutAllowanceOnTheAsset() public {
        address account = _useLiquidityAccount(deposited / 2, 0);
        vm.prank(account);
        asset.forceApprove(address(vault), 0);

        vm.expectRevert();
        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 4, user1.addr, 0);
    }

    /// @dev Back to the default, the safe pays again.
    function test_syncRedeem_liquidityAccount_resetToTheSafe() public {
        address account = _useLiquidityAccount(deposited / 4, 0);
        vm.prank(safe.addr);
        vault.setLiquidityAccount(address(0));
        uint256 safeBefore = assetBalance(safe.addr);

        uint256 expected = vault.previewSyncRedeem(userShares / 4);
        vm.prank(user1.addr);
        vault.syncRedeem(userShares / 4, user1.addr, 0);

        assertEq(assetBalance(safe.addr), safeBefore - expected, "paid from the safe");
        assertEq(assetBalance(account), deposited / 4, "the former account must not be touched");
    }

    /// @dev The default follows the safe when the safe is updated.
    function test_liquidityAccount_defaultFollowsTheSafe() public {
        address newSafe = makeAddr("newSafe");
        vm.prank(vault.owner());
        vault.updateSafe(newSafe);

        assertEq(vault.liquidityAccount(), newSafe);
    }

    /// @dev The buffer cannot use the unwind to move the liquidity account.
    function test_syncRedeem_reentrancyFromBuffer_cannotMoveTheLiquidityAccount() public {
        _supplyBuffer(deposited);
        buffer.onWithdraw(address(vault), abi.encodeCall(vault.setLiquidityAccount, (address(buffer))));

        vm.prank(user1.addr);
        vault.syncRedeem(userShares, user1.addr, 0);

        assertFalse(buffer.hookSucceeded());
        assertEq(bytes4(buffer.hookResult()), OnlySafe.selector);
        assertEq(vault.liquidityAccount(), safe.addr);
    }

    // ********************* fuzz ********************* //

    /// @dev Any redeem the idle assets plus the buffer can pay succeeds and unwinds only what is missing.
    function testFuzz_syncRedeem_unwind(
        uint256 toBuffer,
        uint256 shares,
        uint256 yield
    ) public {
        toBuffer = bound(toBuffer, 0, deposited);
        shares = bound(shares, 1, userShares);
        yield = bound(yield, 0, deposited);

        if (toBuffer > 0) _supplyBuffer(toBuffer);
        if (yield > 0) {
            vm.prank(user2.addr);
            asset.safeTransfer(address(buffer), yield);
        }

        uint256 idle = assetBalance(safe.addr);
        uint256 bufferSharesBefore = buffer.balanceOf(safe.addr);
        uint256 expected = vault.previewSyncRedeem(shares);
        uint256 totalAssetsBefore = vault.totalAssets();
        uint256 ppsBefore = _pricePerShare();

        // skip the cases where rounding leaves the buffer 1 wei short
        vm.assume(idle + buffer.maxWithdraw(safe.addr) >= expected);

        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);

        assertEq(assets, expected);
        assertEq(assetBalance(user1.addr), expected);
        assertEq(vault.totalAssets(), totalAssetsBefore - expected);
        assertGe(_pricePerShare(), ppsBefore);
        if (expected <= idle) {
            assertEq(assetBalance(safe.addr), idle - expected);
            assertEq(buffer.balanceOf(safe.addr), bufferSharesBefore);
        } else {
            assertEq(assetBalance(safe.addr), 0);
            assertLt(buffer.balanceOf(safe.addr), bufferSharesBefore);
        }
        assertEq(assetBalance(address(vault)), 0);
    }
}

contract TestSyncRedeemUnwindWithFees is SyncRedeemUnwindBase {
    function setUp() public {
        _setUp(200);
    }

    function test_syncRedeem_exitFeeAndHaircut_withUnwind() public {
        vm.prank(admin.addr);
        vault.updateRates(Rates({managementRate: 0, performanceRate: 0, entryRate: 0, exitRate: 200, haircutRate: 300}));
        vm.warp(block.timestamp + 1);
        _supplyBuffer(deposited);

        uint256 shares = userShares / 2;
        uint256 expected = vault.previewSyncRedeem(shares);
        uint256 ppsBefore = _pricePerShare();

        vm.prank(user1.addr);
        uint256 assets = vault.syncRedeem(shares, user1.addr, 0);

        assertEq(assets, expected);
        assertEq(assetBalance(user1.addr), expected);
        assertEq(assetBalance(safe.addr), 0);
        // remaining holders are not diluted
        assertGe(_pricePerShare(), ppsBefore);
        assertGt(vault.balanceOf(feeReceiver.addr), 0, "exit fee not taken");
    }
}
