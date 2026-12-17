// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {MockERC20} from "./MockERC20.sol";

interface ITokenReceiver {
    function onTokenReceived() external;
}

/// @notice ERC20 that calls back the hooked address on every transfer it receives, like an ERC777 receive hook.
contract HookERC20 is MockERC20 {
    address public hooked;

    constructor() MockERC20("HookUnderlying", "HUNDER", 18) {}

    /// @notice Sets the address called back on the transfers it receives.
    function setHooked(
        address account
    ) external {
        hooked = account;
    }

    function _update(
        address from,
        address to,
        uint256 value
    ) internal override {
        super._update(from, to, value);
        if (to == hooked) ITokenReceiver(to).onTokenReceived();
    }
}
