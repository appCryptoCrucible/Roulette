// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {
    VRFCoordinatorV2_5Mock
} from "chainlink-brownie-contracts/contracts/src/v0.8/vrf/mocks/VRFCoordinatorV2_5Mock.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {PlayToken} from "../src/PlayToken.sol";
import {Roulette} from "../src/Roulette.sol";
import {IPlayToken} from "../src/interfaces/IPlayToken.sol";
import {IRoulette} from "../src/interfaces/IRoulette.sol";
import {IVault} from "../src/interfaces/IVault.sol";
import {RouletteLib} from "../src/libraries/RouletteLib.sol";

contract VaultStub is IVault {
    uint256 public reserves;
    IPlayToken internal immutable _tok;

    error Unsupported();

    constructor(IPlayToken tok_) {
        _tok = tok_;
    }

    function setReserves(uint256 r) external {
        reserves = r;
    }

    function paused() external pure returns (bool) {
        return false;
    }

    function deposit(address, uint256) external pure {
        revert Unsupported();
    }

    function depositHouseLiquidity(address, uint256) external pure {
        revert Unsupported();
    }

    function redeem(address, uint256) external pure {
        revert Unsupported();
    }

    function withdrawHouseProfit(address, uint256) external pure {
        revert Unsupported();
    }

    function addAcceptedStablecoin(address) external pure {
        revert Unsupported();
    }

    function totalReserves() external view returns (uint256) {
        return reserves;
    }

    function pause() external pure {
        revert Unsupported();
    }

    function unpause() external pure {
        revert Unsupported();
    }

    uint256 public houseContributionNotified;
    bool public failNotifyHouseContribution;

    function setFailNotifyHouseContribution(bool v) external {
        failNotifyHouseContribution = v;
    }

    function notifyHouseContribution(uint256 amount) external override {
        if (failNotifyHouseContribution) revert Unsupported();
        houseContributionNotified += amount;
    }

    function playToken() external view returns (IPlayToken) {
        return _tok;
    }

    function houseReserveWallet() external pure returns (address) {
        return address(0);
    }
}

contract RouletteTest is Test {
    PlayToken internal token;
    VaultStub internal vault;
    VRFCoordinatorV2_5Mock internal vrf;
    Roulette internal roulette;

    address internal admin = makeAddr("admin");
    address internal house = makeAddr("house");
    address internal alice = makeAddr("alice");

    uint256 internal subId;

    function setUp() public {
        token = new PlayToken(admin);
        vault = new VaultStub(IPlayToken(address(token)));
        vault.setReserves(35 * 100 * 100 * 1e6);

        vrf = new VRFCoordinatorV2_5Mock(1 gwei, 1 gwei, 1e18);

        vm.prank(admin);
        subId = vrf.createSubscription();

        roulette = new Roulette(
            IPlayToken(address(token)),
            vault,
            address(vrf),
            subId,
            bytes32(uint256(1)),
            500_000,
            3,
            false,
            house,
            uint96(1e6),
            7200,
            admin
        );

        vm.prank(admin);
        vrf.addConsumer(subId, address(roulette));

        vm.prank(admin);
        vrf.fundSubscription(subId, 100 ether);

        vm.startPrank(admin);
        token.grantRole(token.MINTER_ROLE(), admin);
        token.mint(alice, 1_000_000e6);
        // House must hold and approve PLAY profit; Roulette no longer mints on win.
        token.mint(house, 1_000_000e6);
        vm.stopPrank();

        vm.prank(house);
        token.approve(address(roulette), type(uint256).max);

        vm.prank(alice);
        token.approve(address(roulette), type(uint256).max);
    }

    function test_maxBet_matchesHousePlayAndVaultReferenceViews() public view {
        uint256 houseBal = token.balanceOf(house);
        assertEq(roulette.maxBet(), FixedPointMathLib.fullMulDiv(houseBal, uint256(5), uint256(35 * 100)));
        assertEq(
            roulette.maxStakeReferenceFromVaultReserves(),
            FixedPointMathLib.fullMulDiv(vault.reserves(), uint256(5), uint256(35 * 100))
        );
        assertEq(roulette.housePlayLiquidity(), houseBal);
    }

    function test_placeBet_straight_win_emitsShortfallWhenHouseDrainedBeforeCallback() public {
        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, 1e6);

        deal(address(token), house, 4 * 1e6);
        assertLt(token.balanceOf(house), 35 * 1e6);

        vm.expectEmit(true, true, false, true);
        emit IRoulette.WinProfitShortfall(1, alice, 35 * 1e6);

        uint256[] memory words = new uint256[](1);
        words[0] = 7;
        vrf.fulfillRandomWordsWithOverride(1, address(roulette), words);

        assertEq(token.balanceOf(alice), 1_000_000e6);
    }

    function test_placeBet_loss_emitsWhenNotifyHouseContributionReverts() public {
        vault.setFailNotifyHouseContribution(true);
        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, 1e6);

        vm.expectEmit(true, true, false, true);
        emit IRoulette.HouseContributionNotifyFailed(1, 1e6);

        uint256[] memory words = new uint256[](1);
        words[0] = 8;
        vrf.fulfillRandomWordsWithOverride(1, address(roulette), words);

        assertEq(vault.houseContributionNotified(), 0);
        assertEq(token.balanceOf(house), 1_000_000e6 + 1e6);
    }

    function test_placeBet_straight_win_paysProfitFromHouseAndReturnsStake() public {
        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, 1e6);

        uint256[] memory words = new uint256[](1);
        words[0] = 7;

        vrf.fulfillRandomWordsWithOverride(1, address(roulette), words);

        assertEq(token.balanceOf(alice), 1_000_000e6 + 35 * 1e6);
        assertEq(token.balanceOf(house), 1_000_000e6 - 35 * 1e6);
    }

    function test_placeBet_loss_routesStakeToHouse() public {
        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, 1e6);

        uint256[] memory words = new uint256[](1);
        words[0] = 8;

        vrf.fulfillRandomWordsWithOverride(1, address(roulette), words);

        assertEq(token.balanceOf(house), 1_000_000e6 + 1e6);
        assertEq(token.balanceOf(alice), 1_000_000e6 - 1e6);
        assertEq(vault.houseContributionNotified(), 1e6);
    }

    function test_recoverBet_afterTimeout_refundsPlayer() public {
        vm.prank(alice);
        roulette.placeBet(RouletteLib.BET_STRAIGHT, 7, 1e6);

        vm.warp(block.timestamp + 7201);

        uint256 beforeBal = token.balanceOf(alice);
        vm.prank(alice);
        roulette.recoverBet(1);

        assertEq(token.balanceOf(alice), beforeBal + 1e6);
    }
}
