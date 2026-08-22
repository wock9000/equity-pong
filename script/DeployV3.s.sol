// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {PongToken} from "../src/PongToken.sol";
import {EquityPongV3} from "../src/EquityPongV3.sol";

contract DeployV3 is Script {
    function run() external {
        address pongAddr = vm.envAddress("PONG_ADDR");
        uint256 seedEth = vm.envOr("SEED_WEI", uint256(0.0002 ether));
        uint256 seedPong = vm.envOr("SEED_PONG", uint256(0.2 ether));
        vm.startBroadcast();
        PongToken pong = PongToken(pongAddr);
        EquityPongV3 game = new EquityPongV3(pongAddr);
        pong.approve(address(game), type(uint256).max);
        game.seed{value: seedEth}(seedPong);
        vm.stopBroadcast();
    }
}
