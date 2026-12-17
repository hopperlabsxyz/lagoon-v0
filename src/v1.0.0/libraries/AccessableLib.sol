// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.26;

import {Accessable} from "../Accessable.sol";
import {SanctionsList} from "../interfaces/SanctionsList.sol";
import {AccessMode, TransferMode} from "../primitives/Enums.sol";
import {AddressNotAllowed, TransfersDisabled} from "../primitives/Errors.sol";
import {
    AccessModeUpdated,
    BlacklistUpdated,
    ExternalSanctionsListUpdated,
    TransferModeUpdated,
    WhitelistUpdated
} from "../primitives/Events.sol";
import {RolesLib} from "./RolesLib.sol";

library AccessableLib {
    // keccak256(abi.encode(uint256(keccak256("hopper.storage.Whitelistable")) - 1)) & ~bytes32(uint256(0xff))
    /// @custom:storage-location erc7201:hopper.storage.Whitelistable
    // solhint-disable-next-line const-name-snakecase
    bytes32 private constant accessableStorage = 0x083cc98ab296d1a1f01854b5f7a2f47df4425a56ba7b35f7faa3a336067e4800;

    /// @dev Number of low bits forming the account ID; accounts sharing the other bits have a common owner.
    uint160 internal constant ACCOUNT_ID_OFFSET = 16;

    /// @dev Returns true if the two accounts share their address prefix.
    function haveCommonOwner(
        address account,
        address otherAccount
    ) internal pure returns (bool) {
        return uint160(account) ^ uint160(otherAccount) < 1 << ACCOUNT_ID_OFFSET;
    }

    /// @dev Returns true if `account` is a sub-account of `owner`: same address prefix and no code.
    function isSubAccountOf(
        address account,
        address owner
    ) internal view returns (bool) {
        return haveCommonOwner(account, owner) && account.code.length == 0;
    }

    /// @dev Returns account ID 0 of the address prefix, whose list entry covers every account of the prefix.
    function _prefixAccount(
        address account
    ) private pure returns (address) {
        return address(uint160(account) >> ACCOUNT_ID_OFFSET << ACCOUNT_ID_OFFSET);
    }

    /// @dev Returns the storage struct of the whitelist.
    /// @return _accessableStorage The storage struct of the accessable.
    function _getAccessableStorage() internal pure returns (Accessable.AccessableStorage storage _accessableStorage) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            _accessableStorage.slot := accessableStorage
        }
    }

    /// @notice Adds multiple accounts to the whitelist
    /// @param accounts The addresses to add to the whitelist
    function addToWhitelist(
        address[] memory accounts
    ) public {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();
        uint256 i = 0;
        for (; i < accounts.length;) {
            $.isWhitelisted[accounts[i]] = true;
            emit WhitelistUpdated(accounts[i], true);
            // solhint-disable-next-line no-inline-assembly
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Removes multiple accounts from the whitelist
    /// @param accounts The addresses to remove from the whitelist
    function revokeFromWhitelist(
        address[] memory accounts
    ) public {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();
        uint256 i = 0;
        for (; i < accounts.length;) {
            $.isWhitelisted[accounts[i]] = false;
            emit WhitelistUpdated(accounts[i], false);
            // solhint-disable-next-line no-inline-assembly
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Adds multiple accounts to the blacklist
    /// @param accounts The addresses to add to the blacklist
    function addToBlacklist(
        address[] memory accounts
    ) public {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();
        uint256 i = 0;
        for (; i < accounts.length;) {
            $.isBlacklisted[accounts[i]] = true;
            emit BlacklistUpdated(accounts[i], true);
            // solhint-disable-next-line no-inline-assembly
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Removes multiple accounts from the blacklist
    /// @param accounts The addresses to remove from the blacklist
    function revokeFromBlacklist(
        address[] memory accounts
    ) public {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();
        uint256 i = 0;
        for (; i < accounts.length;) {
            $.isBlacklisted[accounts[i]] = false;
            emit BlacklistUpdated(accounts[i], false);
            // solhint-disable-next-line no-inline-assembly
            unchecked {
                ++i;
            }
        }
    }

    /// @notice Switches the access mode
    /// @param newMode The new access mode
    /// @dev Emits an AccessModeUpdated event with the new mode
    function switchAccessMode(
        AccessMode newMode
    ) public {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();

        $.accessMode = newMode;
        emit AccessModeUpdated(newMode);
    }

    /// @notice Sets the external sanctions list oracle
    /// @param externalSanctionList The new sanctions list contract address
    function setExternalSanctionsList(
        SanctionsList externalSanctionList
    ) public {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();
        emit ExternalSanctionsListUpdated(address($.externalSanctionList), address(externalSanctionList));
        $.externalSanctionList = externalSanctionList;
    }

    /// @notice Sets the transfer mode
    /// @param newMode The new transfer mode
    function setTransferMode(
        TransferMode newMode
    ) public {
        _getAccessableStorage().transferMode = newMode;
        emit TransferModeUpdated(newMode);
    }

    /// @notice Reverts if the transfer mode forbids `caller` moving shares of `from` to `to`, or a party is not allowed
    function checkTransfer(
        address from,
        address to,
        address caller
    ) public view {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();
        TransferMode mode = $.transferMode;
        // still transfer: the vault, to pay a claim, and the super operator
        if (mode == TransferMode.Disabled && caller != address(this) && !RolesLib.isSuperOperator(from, caller)) {
            revert TransfersDisabled();
        }
        if ($.accessMode == AccessMode.Blacklist || mode != TransferMode.Unrestricted) {
            if (!isAllowed(from)) revert AddressNotAllowed(from);
            if (!isAllowed(to)) revert AddressNotAllowed(to);
            if (!isAllowed(caller)) revert AddressNotAllowed(caller);
        }
    }

    /// @notice Returns true if the transfer mode is Disabled
    function isTransferDisabled() internal view returns (bool) {
        return _getAccessableStorage().transferMode == TransferMode.Disabled;
    }

    /// @notice Checks if an account is whitelisted or blacklisted
    /// @dev In v0.6.0, this function is extended to also enforce blacklist checks.
    /// @param account The address of the account to check
    /// @return True if the account is whitelisted or not blacklisted, false otherwise
    function isAllowed(
        address account
    ) public view returns (bool) {
        Accessable.AccessableStorage storage $ = _getAccessableStorage();

        // the vault holds shares in transit (claims, settlements) and must never be blocked
        if (account == address(this)) return true;

        if (RolesLib._getRolesStorage().feeRegistry.protocolFeeReceiver() == account) {
            // if the account is the protocol fee receiver, it is always whitelisted
            return true;
        }

        if (RolesLib._getRolesStorage().superOperator == account) {
            // if the account is the super operator, it is always whitelisted
            return true;
        }

        // if the whitelist is active, we check if the account is whitelisted
        // if the whitelist is in blacklist mode and the account is blacklisted we return false
        // an entry on account ID 0 of a prefix covers every account of the prefix, with or without code (EIP-7702)
        address prefixAccount = _prefixAccount(account);
        bool internalListApproval = $.accessMode == AccessMode.Whitelist
            ? $.isWhitelisted[account] || $.isWhitelisted[prefixAccount]
            : !($.isBlacklisted[account] || $.isBlacklisted[prefixAccount]);

        // by default, we consider that the external sanctions list is not set
        // so we set the external approval to true
        bool externalListApproval = true;

        // if the external sanctions list is defined, we check if the account is not sanctioned
        if ($.externalSanctionList != SanctionsList(address(0))) {
            externalListApproval = !$.externalSanctionList.isSanctioned(account);
        }

        // if the account is approved internally and externally, we return true
        return internalListApproval && externalListApproval;
    }
}
