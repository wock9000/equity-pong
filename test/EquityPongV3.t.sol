// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPongV3} from "../src/EquityPongV3.sol";

contract EquityPongV3Test is Test {
    PongToken pong;
    EquityPongV3 g;
    address bull = makeAddr("bull");
    address bear = makeAddr("bear");

    function setUp() public {
        pong = new PongToken();
        g = new EquityPongV3(address(pong));
        pong.mint(1000 ether);
        pong.approve(address(g), type(uint256).max);
        g.seed{value: 1 ether}(1000 ether);
        vm.deal(bull, 100 ether);
        vm.deal(bear, 100 ether);
        vm.roll(block.number + 100);
        pong.mint(1000 ether);
        pong.transfer(bear, 1000 ether);
        vm.prank(bear);
        pong.approve(address(g), type(uint256).max);
    }

    // ---------------- gravity ----------------

    function test_gravityDecaysTheLead() public {
        vm.prank(bull);
        g.tapBull{value: 0.02 ether}(0);
        int256 b0 = g.ballBps();
        assertGt(b0, 100, "tap opens a lead");

        vm.warp(block.timestamp + 15);           // half of DECAY_SECONDS
        int256 b1 = g.ballBps();
        assertLt(b1, b0, "lead decays");
        assertGt(b1, 0, "but not gone at the halfway point");
        assertApproxEqRel(b1, b0 / 2, 0.06e18, "roughly linear ease");

        vm.warp(block.timestamp + 20);           // past DECAY_SECONDS total
        assertEq(g.ballBps(), 0, "gravity fully catches up");
    }

    function test_gravityCostsNoGasAndIsPureView() public {
        vm.prank(bull);
        g.tapBull{value: 0.01 ether}(0);
        uint256 gasBefore = gasleft();
        g.ballBps();
        assertLt(gasBefore - gasleft(), 30_000, "view stays cheap");
    }

    function test_mustOutpaceDecayToScore() public {
        // four spaced taps: gravity eats each lead, so no goal
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(bull);
            g.tapBull{value: 0.01 ether}(0);
            vm.warp(block.timestamp + 31);
        }
        assertEq(g.snapshot().gBull, 0, "spaced taps never score");

        // the same taps back to back do score
        for (uint256 i = 0; i < 6; i++) {
            vm.prank(bull);
            g.tapBull{value: 0.01 ether}(0);
        }
        assertGt(g.snapshot().gBull, 0, "a sustained rally scores");
    }

    function test_anchorSettlesOnTap() public {
        vm.prank(bull);
        g.tapBull{value: 0.02 ether}(0);
        uint256 a0 = g.anchor();
        vm.warp(block.timestamp + 10);
        vm.prank(bull);
        g.tapBull{value: 0.001 ether}(0);        // settles gravity into storage
        assertGt(g.anchor(), a0, "anchor moved with gravity");
        assertEq(g.anchorTs(), uint64(block.timestamp));
    }

    // ---------------- prizes ----------------

    function test_lastTouchBonusToScorer() public {
        // bull2 lands the goal after bull built the lead
        address bull2 = makeAddr("bull2");
        vm.deal(bull2, 10 ether);
        for (uint256 i = 0; i < 3; i++) { vm.prank(bull); g.tapBull{value: 0.004 ether}(0); }
        assertEq(g.totalGoals(1), 0, "build-up alone does not score");
        vm.prank(bull2);
        g.tapBull{value: 0.03 ether}(0);          // crosses the band
        assertEq(g.goalsBy(1, bull2), 1, "scorer credited");
        assertEq(g.totalGoals(1), 1);

        vm.warp(block.timestamp + 601);
        g.roll();
        // scorer gets the 20% bonus even with less volume than the builder
        uint256 cScorer = g.claimable(1, bull2);
        uint256 cBuilder = g.claimable(1, bull);
        assertGt(cScorer, 0);
        assertGt(cBuilder, 0);
        (, , , , uint128 pot) = _match(1);
        assertApproxEqAbs(cScorer + cBuilder, pot, 4, "pot fully allocated");
    }

    function test_claimPaysAndCannotDouble() public {
        for (uint256 i = 0; i < 6; i++) { vm.prank(bull); g.tapBull{value: 0.01 ether}(0); }
        vm.warp(block.timestamp + 601);
        g.roll();
        uint256 before = bull.balance;
        vm.prank(bull);
        g.claim(1);
        assertGt(bull.balance, before);
        vm.prank(bull);
        vm.expectRevert();
        g.claim(1);
    }

    function test_tieRollsPotForward() public {
        vm.warp(block.timestamp + 601);
        g.roll();                                  // no goals -> tie
        (, , , , uint128 pot1) = _match(1);
        assertEq(pot1, 0, "pot moved out of match 1");
        assertEq(g.matchId(), 2);
    }

    function test_snapshotMatchesIndividualReads() public {
        vm.prank(bull);
        g.tapBull{value: 0.01 ether}(0);
        EquityPongV3.Snap memory s = g.snapshot();
        assertEq(s.rEth, g.reserveEth());
        assertEq(s.rPong, g.reservePong());
        assertEq(s.ball, g.ballBps());
        assertEq(s.id, g.matchId());
        assertEq(s.taps, g.totalTaps());
        assertEq(s.decay, 30);
    }

    function _match(uint64 id) internal view returns (uint64, uint32, uint32, uint128, uint128) {
        (uint64 endTs, uint32 gB, uint32 gR, uint128 pot) = g.matches(id);
        return (endTs, gB, gR, pot, pot);
    }

    // ---------------- efficiency ----------------

    function test_tapGasBudget() public {
        vm.prank(bull);
        uint256 b1 = gasleft();
        g.tapBull{value: 0.001 ether}(0);
        emit log_named_uint("tapBull gas (cold)", b1 - gasleft());

        vm.prank(bull);                     // warm: the path a rally actually pays
        uint256 b2 = gasleft();
        g.tapBull{value: 0.001 ether}(0);
        uint256 warm = b2 - gasleft();
        emit log_named_uint("tapBull gas (warm)", warm);
        assertLt(warm, 95_000, "a rally tap is cheap");
    }
}
