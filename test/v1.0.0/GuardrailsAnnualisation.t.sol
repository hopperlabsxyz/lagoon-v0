// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";

import {BaseTest} from "./Base.sol";
import {GuardrailsLib} from "@src/v1.0.0/libraries/GuardrailsLib.sol";
import {Guardrails} from "@src/v1.0.0/primitives/Struct.sol";

/// @notice Guardrails annualisation (audit M-5): the yearly variation is exact for any gap and defined for a
/// zero gap.
contract TestGuardrailsAnnualisation is BaseTest {
    function setUp() public {
        setUpVault(0, 0, 0);
        vm.startPrank(admin.addr);
        vault.updateGuardrails(Guardrails({upperRate: ratePerYearToBips(20), lowerRate: negRatePerYearToBips(-20)}));
        vault.updateActivated(true);
        vm.stopPrank();
    }

    /// @dev +100% over two years is +50% a year: the truncated scale used to read it as 0%.
    function test_isCompliant_doublingOverTwoYears_isNotCompliant() public view {
        assertFalse(vault.isCompliant(1e18, 2e18, 2 * GuardrailsLib.ONE_YEAR));
    }

    function test_isCompliant_halvingOverTwoYears_isNotCompliant() public view {
        assertFalse(vault.isCompliant(2e18, 1e18, 2 * GuardrailsLib.ONE_YEAR));
    }

    /// @dev +40% and -40% over two years are +-20% a year: right at the 20% guardrails.
    function test_isCompliant_twoYearsWithinGuardrails_isCompliant() public view {
        assertTrue(vault.isCompliant(1e18, 14e17, 2 * GuardrailsLib.ONE_YEAR));
        assertTrue(vault.isCompliant(1e18, 6e17, 2 * GuardrailsLib.ONE_YEAR));
    }

    /// @dev +10% in eight months is +15% a year; the old integer scale (1) read it as +10%.
    function test_isCompliant_fractionOfAYear_isExact() public {
        vm.prank(admin.addr);
        vault.updateGuardrails(Guardrails({upperRate: ratePerYearToBips(14), lowerRate: 0}));
        assertFalse(vault.isCompliant(1e18, 11e17, GuardrailsLib.ONE_YEAR * 2 / 3));

        vm.prank(admin.addr);
        vault.updateGuardrails(Guardrails({upperRate: ratePerYearToBips(16), lowerRate: 0}));
        assertTrue(vault.isCompliant(1e18, 11e17, GuardrailsLib.ONE_YEAR * 2 / 3));
    }

    /// @dev A gap longer than a year is annualised too: +60% over three years is +20% a year.
    function test_isCompliant_gapLongerThanAYear_isAnnualised() public view {
        assertTrue(vault.isCompliant(1e18, 16e17, 3 * GuardrailsLib.ONE_YEAR));
        assertFalse(vault.isCompliant(1e18, 1_600_000_000_000_000_003, 3 * GuardrailsLib.ONE_YEAR));
    }

    function test_isCompliant_zeroGap_onlyAllowsUnchangedPps() public view {
        assertTrue(vault.isCompliant(1e18, 1e18, 0));
        assertFalse(vault.isCompliant(1e18, 1e18 + 1, 0));
        assertFalse(vault.isCompliant(1e18, 1e18 - 1, 0));
    }

    /// @dev End to end: a valuation that doubles the price two years after the last one is refused.
    function test_updateNewTotalAssets_revertsOnDoublingAfterTwoYears() public {
        dealAndApproveAndWhitelist(user1.addr);
        uint256 amount = 10 ** vault.underlyingDecimals();
        requestDeposit(amount, user1.addr);
        updateAndSettle(0);
        vm.warp(block.timestamp + 2 * GuardrailsLib.ONE_YEAR);

        vm.prank(vault.valuationManager());
        vm.expectRevert(GuardrailsViolation.selector);
        vault.updateNewTotalAssets(2 * amount);

        vm.prank(vault.valuationManager());
        vault.updateNewTotalAssets(amount * 119 / 100);
    }
}
