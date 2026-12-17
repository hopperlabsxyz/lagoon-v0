// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import "./VaultHelper.sol";

import {BaseTest} from "./Base.sol";
import {MockSanctionsList} from "./mocks/MockSanctionsList.sol";

/// @notice Sanctions oracle at initialisation (audit M-6): the address given in the init struct is used.
contract TestInitExternalSanctionsList is BaseTest {
    MockSanctionsList sanctions;

    function setUp() public {
        sanctions = new MockSanctionsList();
        externalSanctionsList = address(sanctions);
        setUpVault(0, 0, 0);
        whitelist(user1.addr);
    }

    function test_initialize_setsExternalSanctionsList() public {
        assertTrue(vault.isAllowed(user1.addr));
        sanctions.setSanctioned(user1.addr, true);
        assertFalse(vault.isAllowed(user1.addr));
    }

    /// @dev End to end: a sanctioned user is refused from the first block, with no call to the setter.
    function test_requestDeposit_revertsForSanctionedUserRightAfterInit() public {
        dealAndApprove(user1.addr);
        uint256 amount = 10 ** vault.underlyingDecimals();
        sanctions.setSanctioned(user1.addr, true);

        vm.prank(user1.addr);
        vm.expectRevert(abi.encodeWithSelector(AddressNotAllowed.selector, user1.addr));
        vault.requestDeposit(amount, user1.addr, user1.addr);
    }
}
