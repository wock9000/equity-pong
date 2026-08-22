// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPong} from "../src/EquityPong.sol";
import {MockPriceOracle} from "../src/MockPriceOracle.sol";
import {EarningsRaid} from "../src/EarningsRaid.sol";

contract DeployRaid is Script {
    function run() external {
        address pongAddr = vm.envAddress("PONG_ADDR");
        vm.startBroadcast();
        PongToken pong = PongToken(pongAddr);
        // raid venue: a second, independent ETH/PONG pool
        EquityPong raidPool = new EquityPong(pongAddr);
        MockPriceOracle oracle = new MockPriceOracle(0.001 ether);
        EarningsRaid raid = new EarningsRaid(address(raidPool), pongAddr, address(oracle));
        // seed the raid pool at the oracle price: 0.001 ETH : 1 PONG
        pong.mint(1 ether);
        pong.approve(address(raidPool), type(uint256).max);
        raidPool.seed{value: 0.001 ether}(1 ether);
        vm.stopBroadcast();
    }
}
