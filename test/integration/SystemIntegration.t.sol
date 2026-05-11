// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {
    VRFCoordinatorV2_5Mock
} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/mocks/VRFCoordinatorV2_5Mock.sol";

import {PlayToken} from "../../src/PlayToken.sol";
import {Roulette} from "../../src/Roulette.sol";
import {Vault} from "../../src/Vault.sol";
import {IPlayToken} from "../../src/interfaces/IPlayToken.sol";
import {IVault} from "../../src/interfaces/IVault.sol";
import {RouletteLib} from "../../src/libraries/RouletteLib.sol";
import {MockERC20} from "../mocks/MockERC20.sol";

/// @notice Full stack: ERC20 mintable USDC clone → Vault deposit/redeem → Roulette VRF settle → optional house withdrawal.
contract SystemIntegrationTest is Test {
    MockERC20 internal usdc;
    PlayToken internal play;
    Vault internal vault;
    VRFCoordinatorV2_5Mock internal vrf;
    Roulette internal roulette;

    uint256 internal subId;

    address internal deployer = makeAddr("deployer");
    address internal alice = makeAddr("alice");
    address internal houseReserve = makeAddr("houseReserve");
    address internal houseGov = makeAddr("houseGov");

    uint256 internal constant DEPOSIT = 35_000e6;
    uint256 internal constant BET = 45e6;
    /// @dev Enough PLAY/USDC-backed float on house wallet for worst-case straight win in these tests (`35 * BET`).
    uint256 internal constant HOUSE_LIQUIDITY_SEED = 2_000_000e6;

    function setUp() public {
        vm.startPrank(deployer);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        play = new PlayToken(deployer);
        vault = new Vault(play, houseReserve, deployer);
        vrf = new VRFCoordinatorV2_5Mock(1 gwei, 1 gwei, 1e18);
        subId = vrf.createSubscription();

        roulette = new Roulette(
            IPlayToken(address(play)),
            IVault(address(vault)),
            address(vrf),
            subId,
            bytes32(uint256(1)),
            500_000,
            3,
            false,
            houseReserve,
            uint96(1e6),
            7200,
            deployer
        );

        vrf.addConsumer(subId, address(roulette));
        vrf.fundSubscription(subId, 100 ether);

        play.grantRole(play.MINTER_ROLE(), address(vault));
        vault.grantRole(vault.ROULETTE_ROLE(), address(roulette));
        vault.grantRole(vault.HOUSE_ROLE(), houseGov);
        vault.addAcceptedStablecoin(address(usdc));
        vm.stopPrank();

        vm.startPrank(houseGov);
        usdc.mint(houseGov, HOUSE_LIQUIDITY_SEED);
        usdc.approve(address(vault), HOUSE_LIQUIDITY_SEED);
        vault.depositHouseLiquidity(address(usdc), HOUSE_LIQUIDITY_SEED);
        vm.stopPrank();

        vm.prank(houseReserve);
        play.approve(address(roulette), type(uint256).max);

        usdc.mint(alice, DEPOSIT);

        vm.startPrank(alice);
        usdc.approve(address(vault), type(uint256).max);
        vault.deposit(address(usdc), DEPOSIT);
        play.approve(address(roulette), type(uint256).max);
        vm.stopPrank();

        assertEq(vault.totalReserves(), vault.reserves(address(usdc)), "cached totalReserves tracks sum (G-02)");
    }

    function test_integration_depositBetLossWithdrawHouseAliceRedeem() public {
        assertEq(play.balanceOf(alice), DEPOSIT);
        assertEq(vault.totalReserves(), DEPOSIT + HOUSE_LIQUIDITY_SEED);

        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, BET);

        uint256[] memory words = new uint256[](1);
        words[0] = 8;
        vrf.fulfillRandomWordsWithOverride(1, address(roulette), words);

        assertEq(play.balanceOf(alice), DEPOSIT - BET);
        assertEq(play.balanceOf(houseReserve), BET + HOUSE_LIQUIDITY_SEED);
        assertEq(vault.houseReserveBalance(), BET);

        vm.prank(houseReserve);
        play.transfer(houseGov, BET);

        vm.prank(houseGov);
        play.approve(address(vault), BET);

        uint256 govUsdcBefore = usdc.balanceOf(houseGov);
        vm.prank(houseGov);
        vault.withdrawHouseProfit(address(usdc), BET);
        assertEq(usdc.balanceOf(houseGov) - govUsdcBefore, BET);
        assertEq(vault.houseReserveBalance(), 0);
        assertEq(vault.totalReserves(), DEPOSIT + HOUSE_LIQUIDITY_SEED - BET);

        uint256 aliceRemaining = play.balanceOf(alice);
        vm.startPrank(alice);
        play.approve(address(vault), aliceRemaining);
        vault.redeem(address(usdc), aliceRemaining);
        vm.stopPrank();

        assertEq(play.balanceOf(alice), 0);
        assertEq(usdc.balanceOf(alice), DEPOSIT - BET);
        assertEq(vault.totalReserves(), HOUSE_LIQUIDITY_SEED);
    }

    function test_integration_depositWinRedeemProfitFromHouseLiquidity() public {
        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, BET);

        uint256[] memory words = new uint256[](1);
        words[0] = 7;
        vrf.fulfillRandomWordsWithOverride(1, address(roulette), words);

        uint256 profit = RouletteLib.calculatePayout(RouletteLib.BET_STRAIGHT, BET);
        uint256 alicePlay = play.balanceOf(alice);
        assertEq(alicePlay, DEPOSIT + profit);

        vm.startPrank(alice);
        play.approve(address(vault), DEPOSIT);
        vault.redeem(address(usdc), DEPOSIT);
        vm.stopPrank();

        assertEq(usdc.balanceOf(alice), DEPOSIT);
        assertEq(play.balanceOf(alice), profit);
        assertEq(vault.totalReserves(), HOUSE_LIQUIDITY_SEED);
        assertEq(vault.houseReserveBalance(), 0);
    }
}
