// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Per-chain parameters for deployment and integration tests. Unknown values stay at **zero** sentinels;
/// fill from authoritative registries per target network - never substitute guessed mainnet addresses as "real" here.
struct NetworkConfig {
    /// @dev USDC token - set per network (0 = unset).
    address usdc;
    /// @dev USDT (or bridged equivalent) - set per network (0 = unset).
    address usdt;
    /// @dev Chainlink VRF subscription id - set per network / after VRF subscription (0 = unset).
    uint256 vrfSubId;
    /// @dev VRF key hash for the target coordinator - set per network (0x0 = unset).
    bytes32 vrfKeyHash;
    /// @dev VRF coordinator - set per network (0 = unset).
    address vrfCoordinator;
}

library NetworkConfigLib {
    /// @return cfg All-zero sentinels; comments in call sites must record real addresses per deployment.
    function unset() internal pure returns (NetworkConfig memory cfg) {
        return NetworkConfig({
            usdc: address(0), usdt: address(0), vrfSubId: 0, vrfKeyHash: bytes32(0), vrfCoordinator: address(0)
        });
    }
}
