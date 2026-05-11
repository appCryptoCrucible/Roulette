// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IPlayToken} from "./IPlayToken.sol";

/// @title IVault
/// @notice Vault for accepted stablecoins: mints and burns PLAY 1:1 (6 decimals) against reserves, and books house profit against PLAY moved on-chain.
interface IVault {
    /// @notice Returns true while vault entrypoints gated by `whenNotPaused` must revert.
    function paused() external view returns (bool);

    /// @notice User deposit: pull `amount` of `stablecoin` from `msg.sender`, credit per-token reserves, mint PLAY to `msg.sender`.
    function deposit(address stablecoin, uint256 amount) external;

    /// @notice `HOUSE_ROLE` only: pull `amount` of `stablecoin` from `msg.sender`, credit reserves, mint PLAY 1:1 to `houseReserveWallet` for operational float and win profit payouts.
    function depositHouseLiquidity(address stablecoin, uint256 amount) external;

    /// @notice Burns `amount` PLAY from `msg.sender` via allowance and pays `amount` of the chosen accepted `stablecoin` from vault holdings.
    function redeem(address stablecoin, uint256 amount) external;

    /// @notice `HOUSE_ROLE`: withdraw house profit — pulls `amount` PLAY from `msg.sender` into the vault (requires prior `approve`), burns it, sends `amount` of `stablecoin` to `msg.sender`. BOOKED `houseReserveBalance` and per-token `reserves` must cover `amount`.
    function withdrawHouseProfit(address stablecoin, uint256 amount) external;

    /// @notice `DEFAULT_ADMIN_ROLE` only: whitelist `token` as an accepted backing stablecoin.
    function addAcceptedStablecoin(address token) external;

    /// @notice Returns the sum of `reserves` across all accepted stablecoins (O(1) via cached sum on `Vault`).
    function totalReserves() external view returns (uint256 total);

    /// @notice Pauses user-facing vault operations that respect `whenNotPaused`. Caller must hold `PAUSER_ROLE`.
    function pause() external;

    /// @notice Resumes vault operations paused via `pause()`. Caller must hold `PAUSER_ROLE`.
    function unpause() external;

    /// @notice The PLAY token configured at vault deployment (immutable).
    function playToken() external view returns (IPlayToken);

    /// @notice Address that receives PLAY minted by `depositHouseLiquidity` (house operational / payout wallet on the token side).
    function houseReserveWallet() external view returns (address);

    /// @notice `ROULETTE_ROLE` only: increment booked house profit by `amount` (PLAY already transferred to `houseReserveWallet` in the same loss flow).
    function notifyHouseContribution(uint256 amount) external;
}
