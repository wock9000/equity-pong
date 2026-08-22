// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPong} from "../src/EquityPong.sol";

contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        PongToken pong = new PongToken();
        EquityPong game = new EquityPong(address(pong));
        // seed the micro-pool: 0.005 ETH : 5 PONG (price 0.001 ETH/PONG)
        pong.mint(5 ether);
        pong.approve(address(game), type(uint256).max);
        game.seed{value: 0.005 ether}(5 ether);
        vm.stopBroadcast();
    }
}
