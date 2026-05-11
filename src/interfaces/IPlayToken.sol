// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IPlayToken
/// @notice Minimal API for the game PLAY token: role-gated mint/burn and an operator pause that blocks movement and supply changes on enforced paths.
/// @dev Full ERC-20 behavior (including EIP-2612 `permit` where enabled) lives on the concrete `PlayToken` (Solady `ERC20`).
interface IPlayToken {
    /// @notice Returns true while mint, burn, and transfer entrypoints that enforce pause must revert.
    function paused() external view returns (bool);

    /// @notice Mints `amount` of PLAY to `to`. Caller must hold `MINTER_ROLE` on the implementation.
    function mint(address to, uint256 amount) external;

    /// @notice Burns `amount` from the caller's balance.
    function burn(uint256 amount) external;

    /// @notice Burns `amount` from `from`, decrementing the caller's allowance unless allowance is `type(uint256).max` (unlimited).
    function burnFrom(address from, uint256 amount) external;

    /// @notice Activates the transfer/supply pause. Caller must hold `PAUSER_ROLE`.
    function pause() external;

    /// @notice Clears the transfer/supply pause. Caller must hold `PAUSER_ROLE`.
    function unpause() external;
}
