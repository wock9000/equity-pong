// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPongToken {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @title EquityPongV3 — the ball is the price, and the market pulls it back.
///
/// V3 adds the mechanic that turns a button into a game:
///
///   GRAVITY. The anchor eases toward the live price over DECAY_SECONDS, so any
///   lead melts continuously. Scoring means out-pushing the decay, not tapping
///   N times. It costs zero gas (pure function of block.timestamp) and it means
///   the ball keeps moving between transactions — a client can mirror the curve
///   exactly and render motion with no network in the loop.
///
///   LAST TOUCH. BONUS_BPS of the pot is split among players who actually
///   landed goals, so the killing blow is worth fighting for. The remainder
///   splits pro-rata to ETH volume on the winning team.
///
/// Storage is packed so a tap dirties as few slots as possible:
///   slot A: reserveEth(128) | reservePong(128)
///   slot B: anchor(128) | anchorTs(64) | matchId(64)
///   slot C: match endTs(64) | gBull(32) | gBear(32) | pot(128)
contract EquityPongV3 {
    IPongToken public immutable pong;

    uint128 public reserveEth;
    uint128 public reservePong;

    uint128 public anchor;      // price (1e18), settled as of anchorTs
    uint64 public anchorTs;
    uint64 public matchId;

    struct Match { uint64 endTs; uint32 gBull; uint32 gBear; uint128 pot; }
    struct Vol { uint128 bull; uint128 bear; }

    mapping(uint64 => Match) public matches;
    mapping(uint64 => Vol) public vols;
    mapping(uint64 => mapping(uint8 => mapping(address => uint256))) public contribution;
    mapping(uint64 => mapping(address => uint32)) public goalsBy;
    mapping(uint64 => uint32) public totalGoals;
    mapping(uint64 => mapping(address => bool)) public claimed;

    uint256 public constant GOAL_BPS = 500;
    uint256 public constant FEE_BPS = 30;
    uint256 public constant PROTOCOL_FEE_BPS = 100;
    uint256 public constant BONUS_BPS = 2000;
    uint256 public constant DECAY_SECONDS = 30;
    uint256 public constant MATCH_SECONDS = 600;
    uint256 public constant MIN_SEED = 0.0001 ether;

    uint256 public totalTaps;
    uint256 public scoreBulls;
    uint256 public scoreBears;

    event Tap(address indexed player, bool indexed isBull, uint256 amountIn, uint256 amountOut,
              int256 ballBps, uint64 indexed matchId);
    event Goal(bool bullsScored, uint64 indexed matchId, address indexed scorer, uint32 gBull, uint32 gBear);
    event MatchStart(uint64 indexed matchId, uint64 endTs, uint128 carriedPot);
    event MatchEnd(uint64 indexed matchId, int8 winner, uint128 pot);
    event Claimed(uint64 indexed matchId, address indexed who, uint256 payout);

    constructor(address _pong) {
        pong = IPongToken(_pong);
        _startMatch(0);
    }

    // ------------------------------------------------------------- views

    function price() public view returns (uint256) {
        uint256 p = reservePong;
        return p == 0 ? 0 : (uint256(reserveEth) * 1e18) / p;
    }

    /// The anchor as of `ts`, eased toward the live price. This is gravity.
    function anchorAt(uint256 ts) public view returns (uint256) {
        uint256 a = anchor;
        if (a == 0) return 0;
        uint256 elapsed = ts > anchorTs ? ts - anchorTs : 0;
        if (elapsed == 0) return a;
        uint256 p = price();
        if (elapsed >= DECAY_SECONDS) return p;
        return p > a
            ? a + ((p - a) * elapsed) / DECAY_SECONDS
            : a - ((a - p) * elapsed) / DECAY_SECONDS;
    }

    function ballBps() public view returns (int256) {
        uint256 p = price();
        uint256 a = anchorAt(block.timestamp);
        if (p == 0 || a == 0) return 0;
        return (int256(p) * 10_000) / int256(a) - 10_000;
    }

    struct Snap {
        uint128 rEth; uint128 rPong; uint256 anchorNow; int256 ball;
        uint64 id; uint64 endTs; uint32 gBull; uint32 gBear; uint128 pot;
        uint128 volBull; uint128 volBear; uint256 taps; uint64 nowTs; uint64 decay;
        uint256 scoreBull; uint256 scoreBear;
    }

    /// Everything a client needs, in ONE call.
    function snapshot() external view returns (Snap memory s) {
        Match storage m = matches[matchId];
        Vol storage v = vols[matchId];
        s = Snap({
            rEth: reserveEth, rPong: reservePong, anchorNow: anchorAt(block.timestamp),
            ball: ballBps(), id: matchId, endTs: m.endTs, gBull: m.gBull, gBear: m.gBear,
            pot: m.pot, volBull: v.bull, volBear: v.bear, taps: totalTaps,
            nowTs: uint64(block.timestamp), decay: uint64(DECAY_SECONDS),
            scoreBull: scoreBulls, scoreBear: scoreBears
        });
    }

    function claimable(uint64 id, address who) external view returns (uint256) {
        if (id == 0 || id >= matchId || claimed[id][who]) return 0;
        int8 w = _winnerOf(id);
        if (w == 0) return 0;
        return _payout(id, who, w, matches[id].pot);
    }

    // --------------------------------------------------------- liquidity

    function seed(uint256 pongAmount) external payable {
        require(msg.value >= MIN_SEED && pongAmount > 0, "min seed");
        require(pong.transferFrom(msg.sender, address(this), pongAmount), "transfer");
        if (reserveEth == 0) {
            anchor = uint128((msg.value * 1e18) / pongAmount);
            anchorTs = uint64(block.timestamp);
        }
        reserveEth += uint128(msg.value);
        reservePong += uint128(pongAmount);
    }

    // -------------------------------------------------------------- taps

    function tapBull(uint256 minOut) external payable returns (uint256 out) {
        require(msg.value > 0, "no eth");
        _roll();
        uint256 E = reserveEth;
        uint256 P = reservePong;
        uint256 fee;
        unchecked {
            fee = (msg.value * PROTOCOL_FEE_BPS) / 10_000;
            uint256 inEff = ((msg.value - fee) * (10_000 - FEE_BPS)) / 10_000;
            out = (P * inEff) / (E + inEff);
        }
        require(out >= minOut && out < P, "slippage");
        _settleAnchor();
        reserveEth = uint128(E + msg.value - fee);
        reservePong = uint128(P - out);
        require(pong.transfer(msg.sender, out), "transfer");
        _score(msg.sender, true, msg.value, out, fee);
    }

    function tapBear(uint256 amountIn, uint256 minOut) external returns (uint256 out) {
        require(amountIn > 0, "no pong");
        _roll();
        require(pong.transferFrom(msg.sender, address(this), amountIn), "transfer");
        uint256 E = reserveEth;
        uint256 P = reservePong;
        uint256 payout;
        uint256 fee;
        unchecked {
            uint256 inEff = (amountIn * (10_000 - FEE_BPS)) / 10_000;
            out = (E * inEff) / (P + inEff);
            fee = (out * PROTOCOL_FEE_BPS) / 10_000;
            payout = out - fee;
        }
        require(payout >= minOut && out < E, "slippage");
        _settleAnchor();
        reserveEth = uint128(E - out);
        reservePong = uint128(P + amountIn);
        (bool ok,) = msg.sender.call{value: payout}("");
        require(ok, "eth send");
        _score(msg.sender, false, amountIn, payout, fee);
    }

    /// Freeze gravity's progress into storage before the reserves move.
    function _settleAnchor() internal {
        uint256 a = anchorAt(block.timestamp);
        if (a != anchor) anchor = uint128(a);
        anchorTs = uint64(block.timestamp);
    }

    function _score(address player, bool isBull, uint256 in_, uint256 out_, uint256 fee) internal {
        unchecked { totalTaps += 1; }
        uint64 id = matchId;
        Match storage m = matches[id];
        m.pot += uint128(fee);

        uint256 vol = isBull ? in_ : out_;
        if (isBull) vols[id].bull += uint128(vol);
        else vols[id].bear += uint128(vol);
        contribution[id][isBull ? 1 : 2][player] += vol;

        int256 ball = ballBps();
        emit Tap(player, isBull, in_, out_, ball, id);

        if (ball >= int256(GOAL_BPS) || ball <= -int256(GOAL_BPS)) {
            bool bulls = ball > 0;
            if (bulls) { m.gBull += 1; scoreBulls += 1; } else { m.gBear += 1; scoreBears += 1; }
            goalsBy[id][player] += 1;
            totalGoals[id] += 1;
            anchor = uint128(price());
            anchorTs = uint64(block.timestamp);
            emit Goal(bulls, id, player, m.gBull, m.gBear);
        }
    }

    // ----------------------------------------------------------- matches

    function _startMatch(uint128 carry) internal {
        matchId += 1;
        uint64 end = uint64(block.timestamp + MATCH_SECONDS);
        matches[matchId] = Match({ endTs: end, gBull: 0, gBear: 0, pot: carry });
        emit MatchStart(matchId, end, carry);
    }

    function _winnerOf(uint64 id) internal view returns (int8) {
        Match storage m = matches[id];
        if (m.gBull > m.gBear) return 1;
        if (m.gBear > m.gBull) return 2;
        return 0;
    }

    function _roll() internal {
        Match storage m = matches[matchId];
        if (block.timestamp <= m.endTs) return;
        int8 w = _winnerOf(matchId);
        uint128 pot = m.pot;
        emit MatchEnd(matchId, w, pot);
        if (w == 0) { m.pot = 0; _startMatch(pot); }   // tie: roll the pot forward
        else _startMatch(0);
    }

    function roll() external { _roll(); }

    // ------------------------------------------------------------- claim

    function _payout(uint64 id, address who, int8 w, uint128 pot) internal view returns (uint256 sum) {
        uint256 bonusPool = (uint256(pot) * BONUS_BPS) / 10_000;
        uint256 volPool = pot - bonusPool;
        uint32 tg = totalGoals[id];
        if (tg > 0) sum += (bonusPool * goalsBy[id][who]) / tg;
        Vol storage v = vols[id];
        uint256 teamVol = w == 1 ? v.bull : v.bear;
        if (teamVol > 0) sum += (volPool * contribution[id][uint8(w)][who]) / teamVol;
    }

    function claim(uint64 id) external {
        require(id > 0 && id < matchId, "match live");
        require(!claimed[id][msg.sender], "claimed");
        int8 w = _winnerOf(id);
        require(w != 0, "tie - pot rolled");
        uint256 payout = _payout(id, msg.sender, w, matches[id].pot);
        require(payout > 0, "nothing to claim");
        claimed[id][msg.sender] = true;
        emit Claimed(id, msg.sender, payout);
        (bool ok,) = msg.sender.call{value: payout}("");
        require(ok, "eth send");
    }

    receive() external payable {}
}
