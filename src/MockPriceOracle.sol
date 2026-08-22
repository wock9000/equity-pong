// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title MockPriceOracle — the "earnings report". Owner steps the fair price;
/// each step is the event that can spawn a boss. On mainnet this role is a
/// Chainlink feed; on testnet it's the raid master's cron.
contract MockPriceOracle {
    uint256 public price;        // scaled 1e18 (e.g. wei of ETH per 1e-18 PONG)
    uint256 public updatedAt;
    address public owner;

    event PriceStep(uint256 oldPrice, uint256 newPrice, uint256 at);

    constructor(uint256 initialPrice) {
        owner = msg.sender;
        price = initialPrice;
        updatedAt = block.timestamp;
    }

    function step(uint256 newPrice) external {
        require(msg.sender == owner, "not owner");
        emit PriceStep(price, newPrice, block.timestamp);
        price = newPrice;
        updatedAt = block.timestamp;
    }
}
