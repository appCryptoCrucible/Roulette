// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";

import {NetworkConfig, NetworkConfigLib} from "./NetworkConfig.sol";
import {IPlayToken} from "../src/interfaces/IPlayToken.sol";
import {IVault} from "../src/interfaces/IVault.sol";
import {PlayToken} from "../src/PlayToken.sol";
import {Roulette} from "../src/Roulette.sol";
import {Vault} from "../src/Vault.sol";

/// @notice Deploys PlayToken → Vault → optional Roulette when VRF env is set (`VRF_COORDINATOR`, subscription id, `VRF_KEY_HASH`).
/// @dev Follow-up: `playToken.grantRole(playToken.MINTER_ROLE(), address(vault))`, accepted stablecoins, `HOUSE_ROLE`, etc.
contract Deploy is Script {
    function run() external returns (PlayToken playToken, Vault vault, Roulette roulette, NetworkConfig memory cfg) {
        cfg = NetworkConfigLib.unset();
        cfg.usdc = vm.envOr("USDC_ADDRESS", address(0));
        cfg.usdt = vm.envOr("USDT_ADDRESS", address(0));
        cfg.vrfCoordinator = vm.envOr("VRF_COORDINATOR", address(0));
        cfg.vrfSubId = vm.envOr("VRF_SUBSCRIPTION_ID", uint256(0));
        cfg.vrfKeyHash = vm.envOr("VRF_KEY_HASH", bytes32(0));

        address deployer = msg.sender;
        address houseWallet = vm.envOr("HOUSE_RESERVE_WALLET", deployer);
        address vaultAdmin = vm.envOr("VAULT_INITIAL_ADMIN", deployer);

        vm.startBroadcast();

        playToken = new PlayToken(deployer);
        vault = new Vault(playToken, houseWallet, vaultAdmin);

        roulette = _tryDeployRoulette(playToken, vault, cfg, houseWallet, deployer);

        if (address(roulette) != address(0)) {
            Vault(address(vault)).grantRole(Vault(address(vault)).ROULETTE_ROLE(), address(roulette));
        }

        vm.stopBroadcast();

        console2.log("PlayToken:", address(playToken));
        console2.log("Vault    :", address(vault));
        console2.log("Roulette :", address(roulette));
        console2.log("Deployer (temporary PlayToken admin):", deployer);
    }

    function _tryDeployRoulette(
        PlayToken playToken_,
        Vault vault_,
        NetworkConfig memory cfg,
        address houseWallet_,
        address initialAdmin_
    ) private returns (Roulette r) {
        if (cfg.vrfCoordinator == address(0) || cfg.vrfSubId == 0 || cfg.vrfKeyHash == bytes32(0)) {
            console2.log("Roulette skipped - set VRF_COORDINATOR, VRF_SUBSCRIPTION_ID, VRF_KEY_HASH per network.");
            return Roulette(address(0));
        }

        r = new Roulette(
            IPlayToken(address(playToken_)),
            IVault(address(vault_)),
            cfg.vrfCoordinator,
            cfg.vrfSubId,
            cfg.vrfKeyHash,
            uint32(vm.envOr("VRF_CALLBACK_GAS_LIMIT", uint256(500_000))),
            uint16(vm.envOr("VRF_REQUEST_CONFIRMATIONS", uint256(3))),
            vm.envOr("VRF_NATIVE_PAYMENT", false),
            houseWallet_,
            uint96(vm.envOr("ROULETTE_MIN_BET", uint256(1e6))),
            vm.envOr("ROULETTE_RECOVERY_TIMEOUT_SECONDS", uint256(7200)),
            initialAdmin_
        );
    }
}
