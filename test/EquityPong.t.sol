// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPong} from "../src/EquityPong.sol";

contract EquityPongTest is Test {
    PongToken pong;
    EquityPong game;
    address bull = makeAddr("bull");
    address bear = makeAddr("bear");

    function setUp() public {
        pong = new PongToken();
        game = new EquityPong(address(pong));
        // seed 1 ETH : 1000 PONG  => price 0.001 ETH/PONG
        pong.mint(1000 ether);
        pong.approve(address(game), type(uint256).max);
        game.seed{value: 1 ether}(1000 ether);

        vm.deal(bull, 10 ether);
        vm.deal(bear, 10 ether);
        vm.roll(block.number + 100);   // mint cooldown
        pong.mint(1000 ether);
        pong.transfer(bear, 1000 ether);
        vm.prank(bear);
        pong.approve(address(game), type(uint256).max);
        vm.roll(block.number + 200);
    }

    function test_initialBallIsZero() public view {
        assertEq(game.ballBps(), 0);
        assertEq(game.scoreBulls(), 0);
    }

    function test_bullTapMovesBallRight() public {
        vm.prank(bull);
        game.tapBull{value: 0.005 ether}(0);
        assertGt(game.ballBps(), 0);
        assertEq(game.totalTaps(), 1);
    }

    function test_bearTapMovesBallLeft() public {
        vm.prank(bear);
        game.tapBear(5 ether, 0);
        assertLt(game.ballBps(), 0);
    }

    function test_bullGoalScoresAndReanchors() public {
        // big buy pushes price > +5%; the crossing tap itself scores
        vm.prank(bull);
        game.tapBull{value: 0.2 ether}(0);
        assertEq(game.scoreBulls(), 1);
        assertEq(game.round_(), 1);
        assertEq(game.ballBps(), 0, "ball re-anchored to 0 after goal");
    }

    function test_bearGoalScores() public {
        vm.prank(bear);
        game.tapBear(200 ether, 0);
        assertEq(game.scoreBears(), 1);
        assertEq(game.ballBps(), 0);
    }

    function test_rallySequence() public {
        // bull pushes, bear pushes back — ball sign flips
        vm.prank(bull);
        game.tapBull{value: 0.02 ether}(0);
        int256 afterBull = game.ballBps();
        vm.prank(bear);
        game.tapBear(25 ether, 0);
        int256 afterBear = game.ballBps();
        assertGt(afterBull, 0);
        assertLt(afterBear, afterBull);
        assertEq(game.totalTaps(), 2);
    }

    function test_mintCapAndCooldown() public {
        vm.expectRevert();
        pong.mint(1001 ether);
        pong.mint(1000 ether);
        vm.expectRevert();
        pong.mint(1 ether);
        vm.roll(block.number + 100);
        pong.mint(1 ether);
    }

    function test_slippageGuard() public {
        vm.prank(bull);
        vm.expectRevert();
        game.tapBull{value: 0.05 ether}(type(uint256).max);
    }
}
