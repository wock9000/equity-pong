// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title PongToken — the ball. Open-mint testnet ERC20 so anyone can play.
contract PongToken {
    string public constant name = "Pong Ball";
    string public constant symbol = "PONG";
    uint8 public constant decimals = 18;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    uint256 public constant MINT_CAP = 1_000 ether;   // per call, keeps taps cheap
    uint256 public constant MINT_COOLDOWN = 100;      // blocks between mints per address
    mapping(address => uint256) public lastMint;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function mint(uint256 amount) external {
        require(amount <= MINT_CAP, "cap");
        require(
            lastMint[msg.sender] == 0 || block.number >= lastMint[msg.sender] + MINT_COOLDOWN,
            "cooldown"
        );
        lastMint[msg.sender] = block.number;
        totalSupply += amount;
        balanceOf[msg.sender] += amount;
        emit Transfer(address(0), msg.sender, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 a = allowance[from][msg.sender];
        if (a != type(uint256).max) {
            require(a >= amount, "allowance");
            allowance[from][msg.sender] = a - amount;
        }
        _move(from, to, amount);
        return true;
    }

    function _move(address from, address to, uint256 amount) internal {
        require(balanceOf[from] >= amount, "balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}
