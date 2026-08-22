// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPongV2} from "../src/EquityPongV2.sol";

contract EquityPongV2Test is Test {
    PongToken pong;
    EquityPongV2 game;
    address bull = makeAddr("bull");
    address bear = makeAddr("bear");

    function setUp() public {
        pong = new PongToken();
        game = new EquityPongV2(address(pong));
        pong.mint(1000 ether);
        pong.approve(address(game), type(uint256).max);
        game.seed{value: 1 ether}(1000 ether);   // price 0.001 ETH/PONG

        vm.deal(bull, 10 ether);
        vm.deal(bear, 10 ether);
        vm.roll(block.number + 100);
        pong.mint(1000 ether);
        pong.transfer(bear, 1000 ether);
        vm.prank(bear);
        pong.approve(address(game), type(uint256).max);
    }

    function _match() internal view returns (uint32 gBull, uint32 gBear, uint256 pot,
                                             bool fin, int8 winner) {
        (, , , gBull, gBear, pot, fin, winner, , ) = game.matchState();
    }

    function test_matchRunning() public view {
        (uint256 id, , uint64 endTs, , , , , , , uint64 nowTs) = game.matchState();
        assertEq(id, 1);
        assertGt(endTs, nowTs);
    }

    function test_tapPaysIntoPotAndContribution() public {
        vm.prank(bull);
        game.tapBull{value: 0.005 ether}(0);
        (, , uint256 pot, , ) = _match();
        assertEq(pot, 0.005 ether * 100 / 10_000, "1% of tap to pot");
        assertEq(game.contribution(1, 1, bull), 0.005 ether);
    }

    function test_goalCountsInMatch() public {
        vm.prank(bull);
        game.tapBull{value: 0.2 ether}(0);
        (uint32 gBull, , , , ) = _match();
        assertEq(gBull, 1);
    }

    function test_finalizeAndWinnerClaim() public {
        // bull scores a goal (big buy), bear just trades volume
        vm.prank(bull);
        game.tapBull{value: 0.2 ether}(0);
        vm.prank(bear);
        game.tapBear(5 ether, 0);
        vm.warp(block.timestamp + 1201);
        game.finalize();
        (, , , , , , , bool fin, int8 winner) = game.matches(1);
        assertTrue(fin);
        assertEq(winner, 1, "bulls win on goals");

        // bull contributed 0.2 ETH vol; bear's volume doesn't count (losing team)
        (, , , , uint256 pot1, , , , ) = game.matches(1);
        uint256 balBefore = bull.balance;
        vm.prank(bull);
        game.claim(1);
        // bull gets pot * (bull vol / total bull vol) = whole pot
        assertEq(bull.balance - balBefore, pot1, "sole bull contributor takes pot");
        // new match started
        (uint256 id2, , , , , , , , , ) = game.matchState();
        assertEq(id2, 2);
    }

    function test_tieRollsPot() public {
        // one goal each -> tie
        vm.prank(bull);
        game.tapBull{value: 0.2 ether}(0);
        vm.prank(bear);
        game.tapBear(300 ether, 0);   // big sell -> bear goal
        vm.warp(block.timestamp + 1201);
        game.finalize();
        (, , uint256 pot, , int8 winner) = _match();
        assertEq(winner, 0, "tie");
        (uint256 id2, , , , , uint256 pot2, , , , ) = game.matchState();
        assertEq(id2, 2);
        assertEq(pot2, pot, "pot rolled into next match");
        // nobody can claim a tie
        vm.prank(bull);
        vm.expectRevert();
        game.claim(1);
    }

    function test_loserCannotClaim() public {
        vm.prank(bull);
        game.tapBull{value: 0.2 ether}(0);
        vm.prank(bear);
        game.tapBear(5 ether, 0);
        vm.warp(block.timestamp + 1201);
        game.finalize();
        vm.prank(bear);
        vm.expectRevert();   // bear contributed only to losing team
        game.claim(1);
    }

    function test_autoRolloverOnFirstTapAfterEnd() public {
        vm.warp(block.timestamp + 1201);
        vm.prank(bull);
        game.tapBull{value: 0.005 ether}(0);   // this tap finalizes + starts match 2
        (uint256 id2, , , uint32 gB, , , , , , ) = game.matchState();
        assertEq(id2, 2);
        // the tap counted toward the NEW match
        assertEq(game.contribution(2, 1, bull), 0.005 ether);
        assertEq(game.contribution(1, 1, bull), 0);
        gB = gB; // silence
    }

    function test_proRataTwoWinners() public {
        vm.prank(bull);
        game.tapBull{value: 0.2 ether}(0);       // bull A: goal + big vol
        address bull2 = makeAddr("bull2");
        vm.deal(bull2, 1 ether);
        vm.prank(bull2);
        game.tapBull{value: 0.2 ether}(0);       // bull B: equal vol
        vm.warp(block.timestamp + 1201);
        game.finalize();
        uint256 b1 = bull.balance;
        vm.prank(bull);
        game.claim(1);
        uint256 b2 = bull2.balance;
        vm.prank(bull2);
        game.claim(1);
        assertApproxEqAbs(bull.balance - b1, bull2.balance - b2, 2, "equal vol = equal split");
    }
}
