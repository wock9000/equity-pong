// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPong} from "../src/EquityPong.sol";
import {MockPriceOracle} from "../src/MockPriceOracle.sol";
import {EarningsRaid} from "../src/EarningsRaid.sol";

contract EarningsRaidTest is Test {
    PongToken pong;
    EquityPong pool;
    MockPriceOracle oracle;
    EarningsRaid raid;
    address whale = makeAddr("whale");
    address raider = makeAddr("raider");
    address sponsor = makeAddr("sponsor");

    function setUp() public {
        pong = new PongToken();
        pool = new EquityPong(address(pong));
        // pool at 0.001 ETH/PONG; oracle agrees
        oracle = new MockPriceOracle(0.001 ether);
        raid = new EarningsRaid(address(pool), address(pong), address(oracle));
        pong.mint(1000 ether);
        pong.approve(address(pool), type(uint256).max);
        pool.seed{value: 1 ether}(1000 ether);

        vm.deal(whale, 10 ether);
        vm.deal(raider, 10 ether);
        vm.deal(sponsor, 10 ether);
        vm.roll(block.number + 100);
        pong.mint(1000 ether);
        pong.transfer(whale, 1000 ether);
        vm.prank(whale);
        pong.approve(address(pool), type(uint256).max);
        vm.startPrank(raider);
        pong.approve(address(raid), type(uint256).max);
        vm.stopPrank();
    }

    function _dislocate() internal {
        // whale sells 200 PONG: pool price drops ~17% below oracle
        vm.prank(whale);
        pool.tapBear(200 ether, 0);
    }

    function test_spawnRequiresDislocation() public {
        vm.expectRevert();
        raid.spawn();
    }

    function test_spawnAndBossState() public {
        _dislocate();
        uint256 id = raid.spawn();
        assertEq(id, 1);
        (uint256 hp0,,, bool alive, bool poolWasRich) = raid.bosses(1);
        assertTrue(alive);
        assertFalse(poolWasRich);       // pool is POOR (below oracle)
        assertGt(hp0, 200);
    }

    function test_attackCreditsDamageAndKills() public {
        _dislocate();
        raid.spawn();
        vm.prank(sponsor);
        raid.sponsor{value: 1 ether}();

        uint256 balBefore = raider.balance;
        // raider buys toward oracle: 0.2 ETH moves pool ~18% up -> through fair value
        vm.prank(raider);
        raid.attackBull{value: 0.2 ether}(0);

        (,, uint256 totalDamage, bool alive,) = raid.bosses(1);
        assertFalse(alive, "boss should be dead");
        assertGt(totalDamage, 0);
        assertEq(raid.damage(1, raider), totalDamage, "sole raider owns all damage");

        // claim pays the pot
        vm.prank(raider);
        raid.claim(1);
        assertEq(raider.balance - balBefore + 0.2 ether, 1 ether, "raider got pot minus attack spend");
    }

    function test_proRataSplit() public {
        _dislocate();
        raid.spawn();
        vm.prank(sponsor);
        raid.sponsor{value: 1 ether}();

        address r2 = makeAddr("raider2");
        vm.deal(r2, 10 ether);
        // raider chips in small, raider2 finishes
        vm.prank(raider);
        raid.attackBull{value: 0.02 ether}(0);
        vm.prank(r2);
        raid.attackBull{value: 0.2 ether}(0);

        (,, uint256 td, bool alive,) = raid.bosses(1);
        assertFalse(alive);
        uint256 d1 = raid.damage(1, raider);
        uint256 d2 = raid.damage(1, r2);
        assertEq(d1 + d2, td);
        assertGt(d2, d1);

        uint256 b1 = raider.balance;
        vm.prank(raider);
        raid.claim(1);
        uint256 b2 = r2.balance;
        vm.prank(r2);
        raid.claim(1);
        uint256 p1 = raider.balance - b1;
        uint256 p2 = r2.balance - b2;
        assertGt(p2, p1, "bigger damage, bigger payout");
        assertApproxEqAbs(p1 + p2, 1 ether, 2, "pot fully distributed");
    }

    function test_noDoubleClaim() public {
        _dislocate();
        raid.spawn();
        vm.prank(sponsor);
        raid.sponsor{value: 1 ether}();
        vm.prank(raider);
        raid.attackBull{value: 0.2 ether}(0);
        vm.prank(raider);
        raid.claim(1);
        vm.prank(raider);
        vm.expectRevert();
        raid.claim(1);
    }

    function test_overshootKillsWithoutFlipFarm() public {
        _dislocate();               // pool poor
        raid.spawn();
        // massive buy overshoots through fair value to the rich side
        vm.prank(raider);
        raid.attackBull{value: 0.8 ether}(0);
        (,, uint256 td, bool alive,) = raid.bosses(1);
        assertFalse(alive, "overshoot through fair value = kill");
        (uint256 hp0,,,,) = raid.bosses(1);
        assertEq(td, hp0, "damage capped at spawn dislocation");
    }

    function test_wrongDirectionZeroDamage() public {
        _dislocate();               // pool poor; correct attack is BULL
        raid.spawn();
        vm.startPrank(whale);
        pong.approve(address(raid), type(uint256).max);
        uint256 tdBefore;
        raid.attackBear(10 ether, 0);   // bear attack makes it WORSE
        vm.stopPrank();
        (,, uint256 td, bool alive,) = raid.bosses(1);
        assertEq(td, 0, "wrong direction deals no damage");
        assertTrue(alive);
    }
}
