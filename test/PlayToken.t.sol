// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {
    IAccessControlDefaultAdminRules
} from "@openzeppelin/contracts/access/extensions/IAccessControlDefaultAdminRules.sol";
import {Test} from "forge-std/Test.sol";

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {PlayToken} from "../src/PlayToken.sol";

contract PlayTokenTest is Test {
    PlayToken internal token;

    address internal alice = makeAddr("alice");
    address internal admin = makeAddr("admin");
    address internal minter = makeAddr("minter");
    address internal pauser = makeAddr("pauser");

    function setUp() public {
        token = new PlayToken(admin);

        vm.startPrank(admin);
        token.grantRole(token.MINTER_ROLE(), minter);
        token.grantRole(token.PAUSER_ROLE(), pauser);
        vm.stopPrank();
    }

    function test_Mint_requiresMinter_role() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, address(this), token.MINTER_ROLE()
            )
        );
        token.mint(alice, 1e6);
    }

    function test_Mint_whenMinter_mintsSixDecimals() public {
        vm.prank(minter);
        token.mint(alice, 1_000_000);
        assertEq(token.balanceOf(alice), 1_000_000);
        assertEq(token.decimals(), 6);
        assertEq(token.totalSupply(), 1_000_000);
    }

    function test_Transfer_blockedWhenPaused_mint_blockedWhenPaused_burn_blockedWhenPaused() public {
        vm.prank(minter);
        token.mint(alice, 1e6);

        vm.prank(pauser);
        token.pause();

        vm.prank(alice);
        vm.expectRevert(PlayToken.EnforcedPause.selector);
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transfer(minter, 1);

        vm.expectRevert(PlayToken.EnforcedPause.selector);
        vm.prank(minter);
        token.mint(alice, 1);

        vm.expectRevert(PlayToken.EnforcedPause.selector);
        vm.prank(alice);
        token.burn(1);

        vm.prank(pauser);
        token.unpause();

        vm.prank(alice);
        assertTrue(token.transfer(minter, 1e6));
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.balanceOf(minter), 1e6);
    }

    function test_TransferFrom_revertsWhenPaused() public {
        vm.prank(minter);
        token.mint(alice, 1e6);
        vm.prank(alice);
        token.approve(minter, type(uint256).max);
        vm.prank(pauser);
        token.pause();
        vm.expectRevert(PlayToken.EnforcedPause.selector);
        vm.prank(minter);
        token.transferFrom(alice, minter, 1e6);
    }

    function test_BurnFrom_consumesAllowance() public {
        vm.prank(minter);
        token.mint(alice, 10e6);

        vm.prank(alice);
        token.approve(minter, 3e6);

        vm.prank(minter);
        token.burnFrom(alice, 3e6);

        assertEq(token.balanceOf(alice), 7e6);
        assertEq(token.allowance(alice, minter), 0);
    }

    function test_Admin_mustBeNonZero_constructor() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControlDefaultAdminRules.AccessControlInvalidDefaultAdmin.selector, address(0)
            )
        );
        new PlayToken(address(0));
    }

    function test_Pause_duplicateUnpause_duplicate_reverts() public {
        vm.prank(pauser);
        token.pause();
        vm.expectRevert(PlayToken.AlreadyPaused.selector);
        vm.prank(pauser);
        token.pause();

        vm.prank(pauser);
        token.unpause();
        vm.expectRevert(PlayToken.AlreadyNotPaused.selector);
        vm.prank(pauser);
        token.unpause();
    }
}
