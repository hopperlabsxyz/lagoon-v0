// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {ERC20, IERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @notice ERC4626 buffer for tests. `withdrawCap` simulates a lack of liquidity, `onWithdraw` a re-entrant call.
contract MockERC4626 is ERC4626 {
    uint256 public withdrawCap = type(uint256).max;

    address public hookTarget;
    bytes public hookData;
    bool public hookSucceeded;
    bytes public hookResult;

    constructor(
        IERC20 asset_
    ) ERC20("Mock Buffer", "mBUF") ERC4626(asset_) {}

    function setWithdrawCap(
        uint256 cap
    ) external {
        withdrawCap = cap;
    }

    /// @notice Calls `target` with `data` from inside the next withdrawal.
    function onWithdraw(
        address target,
        bytes calldata data
    ) external {
        hookTarget = target;
        hookData = data;
    }

    function maxWithdraw(
        address owner
    ) public view override returns (uint256) {
        return Math.min(super.maxWithdraw(owner), withdrawCap);
    }

    function _withdraw(
        address caller,
        address receiver,
        address owner,
        uint256 assets,
        uint256 shares
    ) internal override {
        address target = hookTarget;
        if (target != address(0)) {
            hookTarget = address(0);
            (hookSucceeded, hookResult) = target.call(hookData);
        }
        super._withdraw(caller, receiver, owner, assets, shares);
    }
}
