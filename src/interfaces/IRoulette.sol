// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IRoulette
/// @notice Chainlink VRF-backed European roulette: stakes escrow PLAY until settlement; win profit is paid from PLAY on `houseReserveWallet`, not via mint-on-win inflation from the Vault.
interface IRoulette {
    /// @notice Emitted after a player submits a wager; correlates Chainlink request id with bet inputs.
    event BetPlaced(address indexed player, uint256 indexed requestId, uint8 betType, uint8 betValue, uint256 amount);

    /// @notice Emitted when a request settles: `result` is 0–36, `payout` is profit PLAY paid (0 if none), stake return is separate in implementation.
    event BetResolved(uint256 indexed requestId, uint8 result, bool won, uint256 payout);

    /// @notice Emitted when the player recovers escrow after the recovery timeout.
    event BetRecovered(uint256 indexed requestId, address indexed player, uint256 amount);

    /// @notice Emitted when the house wallet cannot cover the full win profit leg (allowance or balance); stake is still returned on win.
    event WinProfitShortfall(uint256 indexed requestId, address indexed player, uint256 requiredProfitPLAY);

    /// @notice Emitted when `vault.notifyHouseContribution` reverts after loss stake PLAY already moved to `houseReserveWallet`; Vault `houseReserveBalance` misses that increment until operators reconcile externally.
    event HouseContributionNotifyFailed(uint256 indexed requestId, uint256 stakePLAY);

    /// @notice Places a wager: validates bet, pulls `amount` PLAY into escrow, queues one VRF word. Resolved asynchronously in `fulfillRandomWords`.
    function placeBet(uint8 betType, uint8 betValue, uint256 amount) external;

    /// @notice Allows the recorded player for `requestId` to reclaim escrow if the coordinator has not finalized within `recoveryTimeoutSeconds`.
    function recoverBet(uint256 requestId) external;

    /// @notice Upper bound on stake for a new bet, derived from PLAY on `houseReserveWallet` and internal risk constants (`maxStakeReferenceFromVaultReserves` uses backing instead — see below).
    function maxBet() external view returns (uint256);

    /// @notice Same formula as `maxBet()` using `vault.totalReserves()` (aggregate stablecoin backing) instead of PLAY on `houseReserveWallet`; for analytics only — **not** a safe on-chain staking cap versus payout liquidity.
    function maxStakeReferenceFromVaultReserves() external view returns (uint256);

    /// @notice Returns current PLAY.balanceOf(`houseReserveWallet`): liquidity available for profit leg of wins given allowance + balance checks at settlement.
    function housePlayLiquidity() external view returns (uint256);
}
