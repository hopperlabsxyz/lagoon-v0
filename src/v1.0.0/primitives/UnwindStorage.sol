// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

/// @custom:storage-location erc7201:hopper.storage.Unwind
/// @param liquidityBuffer The ERC4626 vault sync redeems pull liquidity from. Zero when disabled.
/// @param liquidityAccount The account sync redeems are paid from, owner of the buffer position. Zero means the safe.
struct UnwindStorage {
    IERC4626 liquidityBuffer;
    address liquidityAccount;
}
