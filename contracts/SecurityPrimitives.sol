// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {IUSDG} from "./interfaces/IUSDG.sol";

/// @notice Minimal 2-step ownership guard with zero-address validation.
abstract contract Ownable2StepLite {
    error Unauthorized();
    error ZeroAddress();

    address public owner;
    address public pendingOwner;

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert ZeroAddress();
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert Unauthorized();
        _;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert Unauthorized();
        address prev = owner;
        owner = pendingOwner;
        pendingOwner = address(0);
        emit OwnershipTransferred(prev, owner);
    }
}

/// @notice Gas-efficient reentrancy lock.
abstract contract ReentrancyGuardLite {
    error ReentrancyDetected();

    uint256 private _lock = 1;

    modifier nonReentrant() {
        if (_lock != 1) revert ReentrancyDetected();
        _lock = 2;
        _;
        _lock = 1;
    }
}

/// @notice Safe ERC-20 + Paxos USDG compliance helpers that tolerate non-standard tokens and missing compliance views.
library SafeUSDGLib {
    error TransferFailed();
    error TransferFromFailed();

    function safeTransfer(address token, address to, uint256 value) internal {
        if (!tryTransfer(token, to, value)) revert TransferFailed();
    }

    function tryTransfer(address token, address to, uint256 value) internal returns (bool) {
        (bool ok, bytes memory data) =
            token.call(abi.encodeWithSelector(IUSDG.transfer.selector, to, value));
        return ok && (data.length == 0 || abi.decode(data, (bool)));
    }

    function safeTransferFrom(address token, address from, address to, uint256 value) internal {
        (bool ok, bytes memory data) =
            token.call(abi.encodeWithSelector(IUSDG.transferFrom.selector, from, to, value));
        if (!ok || (data.length != 0 && !abi.decode(data, (bool)))) {
            revert TransferFromFailed();
        }
    }

    /// @notice Queries Paxos-style `isFrozen(address)` via staticcall. Returns `false` if token lacks the view.
    function isFrozenSafe(address token, address account) internal view returns (bool) {
        (bool ok, bytes memory data) =
            token.staticcall(abi.encodeWithSelector(IUSDG.isFrozen.selector, account));
        if (!ok || data.length < 32) {
            return false;
        }
        return abi.decode(data, (bool));
    }

    /// @notice Queries Paxos-style `paused()` via staticcall. Returns `false` if token lacks the view.
    function isPausedSafe(address token) internal view returns (bool) {
        (bool ok, bytes memory data) =
            token.staticcall(abi.encodeWithSelector(IUSDG.paused.selector));
        if (!ok || data.length < 32) {
            return false;
        }
        return abi.decode(data, (bool));
    }

    /// @notice Validates EIP-2 low-s canonical ECDSA signature and recovers signer.
    function recoverCanonical(bytes32 digest, uint8 v, bytes32 r, bytes32 s)
        internal
        pure
        returns (address)
    {
        // secp256k1n / 2
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            return address(0);
        }
        if (v != 27 && v != 28) {
            return address(0);
        }
        return ecrecover(digest, v, r, s);
    }
}
