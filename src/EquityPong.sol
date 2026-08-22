// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPongToken {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

/// @title EquityPong — the ball IS the price.
///
/// A micro constant-product AMM (ETH vs PONG) where every tap is a real swap.
/// The ball's x position is the pool price measured in basis points from the
/// round's anchor price. Bulls buy PONG (push ball right); Bears sell PONG
/// (push ball left). When the price exits ±GOAL_BPS from the anchor, the team
/// that pushed it out scores, the crowd hears the horn, and the band re-anchors
/// at the current price — continuous play, no reset transaction.
///
/// Canonical state = (reserveEth, reservePong, anchorPrice, score). The UI is a
/// pure renderer of on-chain state; one gesture = one transaction.
contract EquityPong {
    IPongToken public immutable pong;

    uint256 public reserveEth;
    uint256 public reservePong;

    /// price = reserveEth * 1e18 / reservePong  (wei of ETH per 1e-18 PONG... scaled)
    /// ball (bps from anchor) = (price / anchor - 1) * 10_000
    uint256 public anchor;          // price at last goal/kickoff, scaled 1e18
    uint256 public constant GOAL_BPS = 500;      // ±5% = a goal
    uint256 public constant FEE_BPS = 30;        // 0.3% stays in the pool
    uint256 public constant MIN_SEED = 0.001 ether;

    uint256 public scoreBulls;
    uint256 public scoreBears;
    uint256 public round_;          // increments on every goal
    uint256 public totalTaps;       // lifetime swaps — the demo's public counter

    event Tap(
        address indexed player,
        bool indexed isBull,        // true = buy PONG (push right)
        uint256 amountIn,
        uint256 amountOut,
        int256 ballBps              // ball position after the tap
    );
    event Goal(
        bool indexed bullsScored,
        uint256 indexed round_,
        uint256 scoreBulls,
        uint256 scoreBears,
        uint256 newAnchor
    );
    event Seeded(address indexed who, uint256 ethIn, uint256 pongIn);

    constructor(address _pong) {
        pong = IPongToken(_pong);
    }

    /// Seed liquidity (first seeder sets the initial price 1:1-ish; later seeds proportional).
    function seed(uint256 pongAmount) external payable {
        require(msg.value >= MIN_SEED, "min seed");
        require(pong.transferFrom(msg.sender, address(this), pongAmount), "transfer");
        if (reserveEth == 0) {
            anchor = (msg.value * 1e18) / pongAmount;
        }
        reserveEth += msg.value;
        reservePong += pongAmount;
        emit Seeded(msg.sender, msg.value, pongAmount);
    }

    function price() public view returns (uint256) {
        if (reservePong == 0) return 0;
        return (reserveEth * 1e18) / reservePong;
    }

    /// Ball position in basis points from anchor: -10000..+inf, goal at ±GOAL_BPS.
    function ballBps() public view returns (int256) {
        uint256 p = price();
        if (anchor == 0 || p == 0) return 0;
        return (int256(p) * 10_000) / int256(anchor) - 10_000;
    }

    /// BULLS: buy PONG with ETH — pushes the price (ball) right.
    function tapBull(uint256 minOut) external payable returns (uint256 out) {
        require(msg.value > 0, "no eth");
        uint256 inEff = (msg.value * (10_000 - FEE_BPS)) / 10_000;
        out = (reservePong * inEff) / (reserveEth + inEff);
        require(out >= minOut && out < reservePong, "slippage");
        reserveEth += msg.value;
        reservePong -= out;
        require(pong.transfer(msg.sender, out), "transfer");
        _afterTap(msg.sender, true, msg.value, out);
    }

    /// BEARS: sell PONG for ETH — pushes the price (ball) left.
    function tapBear(uint256 amountIn, uint256 minOut) external returns (uint256 out) {
        require(amountIn > 0, "no pong");
        require(pong.transferFrom(msg.sender, address(this), amountIn), "transfer");
        uint256 inEff = (amountIn * (10_000 - FEE_BPS)) / 10_000;
        out = (reserveEth * inEff) / (reservePong + inEff);
        require(out >= minOut && out < reserveEth, "slippage");
        reservePong += amountIn;
        reserveEth -= out;
        (bool ok,) = msg.sender.call{value: out}("");
        require(ok, "eth send");
        _afterTap(msg.sender, false, amountIn, out);
    }

    /// Shared post-tap bookkeeping: counter, event, goal detection.
    /// Goal check folds into the same tx — the scoring tap IS the goal.
    function _afterTap(address player, bool isBull, uint256 in_, uint256 out_) internal {
        totalTaps += 1;
        int256 ball = ballBps();
        emit Tap(player, isBull, in_, out_, ball);
        if (ball >= int256(GOAL_BPS)) {
            scoreBulls += 1;
            round_ += 1;
            anchor = price();
            emit Goal(true, round_, scoreBulls, scoreBears, anchor);
        } else if (ball <= -int256(GOAL_BPS)) {
            scoreBears += 1;
            round_ += 1;
            anchor = price();
            emit Goal(false, round_, scoreBulls, scoreBears, anchor);
        }
    }

    /// One-call UI snapshot.
    function state()
        external
        view
        returns (
            uint256 _reserveEth,
            uint256 _reservePong,
            int256 _ballBps,
            uint256 _scoreBulls,
            uint256 _scoreBears,
            uint256 _round,
            uint256 _totalTaps
        )
    {
        return (reserveEth, reservePong, ballBps(), scoreBulls, scoreBears, round_, totalTaps);
    }

    receive() external payable {}
}
