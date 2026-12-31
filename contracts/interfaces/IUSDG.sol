// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

/// @title IUSDG
/// @notice Minimal interface covering ERC-20, EIP-2612 permit, and Paxos Global Dollar (USDG) asset protection semantics.
interface IUSDG {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Frozen(address indexed account);
    event Unfrozen(address indexed account);
    event WipedFrozenAddress(address indexed account, uint256 amount);
    event Paused(address indexed account);
    event Unpaused(address indexed account);

    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);

    // EIP-2612
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
    function nonces(address owner) external view returns (uint256);
    function DOMAIN_SEPARATOR() external view returns (bytes32);

    // Paxos compliance / asset protection
    function isFrozen(address account) external view returns (bool);
    function paused() external view returns (bool);
}
