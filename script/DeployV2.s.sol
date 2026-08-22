// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPongV2} from "../src/EquityPongV2.sol";

contract DeployV2 is Script {
    function run() external {
        address pongAddr = vm.envAddress("PONG_ADDR");
        vm.startBroadcast();
        PongToken pong = PongToken(pongAddr);
        EquityPongV2 game = new EquityPongV2(pongAddr);
        // seed small: deployer is near-empty; pool depth grows from play
        pong.approve(address(game), type(uint256).max);
        game.seed{value: 0.0003 ether}(0.3 ether);
        vm.stopBroadcast();
    }
}
