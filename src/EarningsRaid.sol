// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IRaidPool {
    function price() external view returns (uint256);
    function tapBull(uint256 minOut) external payable returns (uint256);
    function tapBear(uint256 amountIn, uint256 minOut) external returns (uint256);
}

interface IPongToken {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IOracle {
    function price() external view returns (uint256);
}

/// @title EarningsRaid — the boss is a price dislocation.
///
/// An oracle step (the "earnings report") knocks the fair price away from the
/// raid pool's AMM price. Whoever is watching calls spawn(): the boss appears
/// with HP equal to the dislocation in basis points. Squads attack by swapping
/// the pool TOWARD the oracle — every basis point of convergence is one point
/// of damage, credited to the attacker. The boss dies when the dislocation
/// closes under KILL_BPS. The sponsor pot (ETH) pays out pro-rata to damage.
///
/// The game's damage function is literally the arbitrage the venue needs:
/// playing = closing the spread = real liquidity work.
contract EarningsRaid {
    IRaidPool public immutable pool;
    IPongToken public immutable pong;
    IOracle public immutable oracle;

    uint256 public constant KILL_BPS = 100;     // boss dies under 1% dislocation
    uint256 public constant MIN_SPAWN_BPS = 200; // no boss under 2% dislocation

    struct Boss {
        uint256 hp0;            // dislocation (bps) at spawn
        uint256 pot;            // ETH sponsored for this boss
        uint256 totalDamage;
        bool alive;
        bool poolWasRich;       // pool above oracle at spawn (bears do the damage)
    }

    uint256 public bossId;
    mapping(uint256 => Boss) public bosses;
    mapping(uint256 => mapping(address => uint256)) public damage;
    mapping(uint256 => mapping(address => bool)) public claimed;

    event Spawn(uint256 indexed bossId, uint256 hp0, uint256 poolPrice, uint256 oraclePrice);
    event Hit(uint256 indexed bossId, address indexed player, uint256 damage, uint256 hpLeft);
    event Kill(uint256 indexed bossId, uint256 totalDamage, uint256 pot);
    event Sponsored(uint256 indexed bossId, address indexed who, uint256 amount);
    event Claimed(uint256 indexed bossId, address indexed who, uint256 payout);

    constructor(address _pool, address _pong, address _oracle) {
        pool = IRaidPool(_pool);
        pong = IPongToken(_pong);
        oracle = IOracle(_oracle);
        // the pool pulls PONG from this contract on bear attacks
        pong.approve(_pool, type(uint256).max);
    }

    /// Live dislocation of pool vs oracle in basis points.
    function dislocationBps() public view returns (uint256) {
        uint256 p = pool.price();
        uint256 o = oracle.price();
        if (p == 0 || o == 0) return 0;
        uint256 hi = p > o ? p : o;
        uint256 lo = p > o ? o : p;
        return ((hi - lo) * 10_000) / lo;
    }

    function hpLeft(uint256 id) public view returns (uint256) {
        Boss storage b = bosses[id];
        if (!b.alive) return 0;
        return dislocationBps();
    }

    /// Spawn the boss off the current oracle-vs-pool gap. Anyone may call.
    function spawn() external returns (uint256) {
        require(bossId == 0 || !bosses[bossId].alive, "boss alive");
        uint256 d = dislocationBps();
        require(d >= MIN_SPAWN_BPS, "no dislocation");
        bossId += 1;
        Boss storage b = bosses[bossId];
        b.hp0 = d;
        b.alive = true;
        b.poolWasRich = pool.price() > oracle.price();
        emit Spawn(bossId, d, pool.price(), oracle.price());
        return bossId;
    }

    /// Sponsor the active boss's pot (or pre-seed the next one if dead).
    function sponsor() external payable {
        require(msg.value > 0, "no eth");
        bosses[bossId].pot += msg.value;
        emit Sponsored(bossId, msg.sender, msg.value);
    }

    /// ATTACK: swap the pool toward the oracle. Damage = bps of convergence.
    /// Bull attacks when pool is BELOW oracle (buy pushes price up to fair).
    function attackBull(uint256 minOut) external payable {
        uint256 before = dislocationBps();
        uint256 out = pool.tapBull{value: msg.value}(minOut);
        require(pong.transfer(msg.sender, out), "pong fwd");
        _credit(before);
    }

    /// Bear attacks when pool is ABOVE oracle (sell pushes price down to fair).
    /// Caller must have approved this contract for `amountIn` PONG.
    function attackBear(uint256 amountIn, uint256 minOut) external {
        uint256 before = dislocationBps();
        require(pong.transferFrom(msg.sender, address(this), amountIn), "pong pull");
        uint256 out = pool.tapBear(amountIn, minOut);
        (bool ok,) = msg.sender.call{value: out}("");
        require(ok, "eth fwd");
        _credit(before);
    }

    function _credit(uint256 dislocBefore) internal {
        Boss storage b = bosses[bossId];
        require(b.alive, "no boss");
        uint256 dislocAfter = dislocationBps();
        bool flipped = (pool.price() > oracle.price()) != b.poolWasRich;
        // An attack that crosses fair value kills the boss outright: credit
        // the full convergence to zero, and NEVER credit the flipped side —
        // otherwise wash-swapping past the oracle could farm damage twice.
        uint256 dmg;
        if (flipped) {
            dmg = dislocBefore;
        } else {
            dmg = dislocAfter < dislocBefore ? dislocBefore - dislocAfter : 0;
        }
        if (dmg > 0) {
            damage[bossId][msg.sender] += dmg;
            b.totalDamage += dmg;
            emit Hit(bossId, msg.sender, dmg, flipped ? 0 : dislocAfter);
        }
        if (flipped || dislocAfter < KILL_BPS) {
            b.alive = false;
            emit Kill(bossId, b.totalDamage, b.pot);
        }
    }

    /// Anyone may check the kill (e.g. if the gap closed via direct pool swaps).
    function checkKill() external {
        Boss storage b = bosses[bossId];
        require(b.alive, "no boss");
        require(dislocationBps() < KILL_BPS, "still alive");
        b.alive = false;
        emit Kill(bossId, b.totalDamage, b.pot);
    }

    /// Claim your pro-rata share of a dead boss's pot.
    function claim(uint256 id) external {
        Boss storage b = bosses[id];
        require(!b.alive && id > 0, "boss alive");
        require(!claimed[id][msg.sender], "claimed");
        uint256 d = damage[id][msg.sender];
        require(d > 0, "no damage");
        claimed[id][msg.sender] = true;
        uint256 payout = b.totalDamage > 0 ? (b.pot * d) / b.totalDamage : 0;
        emit Claimed(id, msg.sender, payout);
        if (payout > 0) {
            (bool ok,) = msg.sender.call{value: payout}("");
            require(ok, "eth send");
        }
    }

    receive() external payable {}
}
