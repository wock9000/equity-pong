// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPongToken {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
}

/// @title EquityPongV2 — the ball is the price, and the winning team takes the pot.
///
/// V1 mechanics: micro constant-product AMM (ETH vs PONG); ball = price in bps
/// from the round anchor; ±GOAL_BPS = a goal; band re-anchors on the score.
///
/// V2 adds the prize economy:
///   - Matches are MATCH_SECONDS long (wall clock; Arbitrum block.number is the
///     L1 number, so time is the only sane clock here).
///   - Every tap pays PROTOCOL_FEE_BPS of its ETH value into the match pot.
///   - Every tap records the player's ETH-volume contribution to their team.
///   - finalize() (permissionless, any time after the clock runs out) awards
///     the match to the team with more goals; ties roll the pot forward.
///   - Winners claim pro-rata to their contribution. The next match starts on
///     the first tap after finalization.
contract EquityPongV2 {
    IPongToken public immutable pong;

    uint256 public reserveEth;
    uint256 public reservePong;
    uint256 public anchor;
    uint256 public constant GOAL_BPS = 500;
    uint256 public constant FEE_BPS = 30;          // stays in the pool (LP fee)
    uint256 public constant PROTOCOL_FEE_BPS = 100; // 1% of tap value -> match pot
    uint256 public constant MIN_SEED = 0.0002 ether;
    uint256 public constant MATCH_SECONDS = 1200;   // 20-minute matches

    struct Match {
        uint64 startTs;
        uint64 endTs;
        uint32 goalsBulls;
        uint32 goalsBears;
        uint256 pot;
        uint256 volBulls;      // total ETH-volume contributed by bulls
        uint256 volBears;
        bool finalized;
        int8 winner;           // 0 = undecided/tie, 1 = bulls, 2 = bears
    }

    uint256 public matchId;
    mapping(uint256 => Match) public matches;
    // matchId => team(1 bull, 2 bear) => player => ETH volume
    mapping(uint256 => mapping(uint8 => mapping(address => uint256))) public contribution;
    mapping(uint256 => mapping(address => bool)) public claimed;

    uint256 public scoreBulls;   // lifetime goals
    uint256 public scoreBears;
    uint256 public totalTaps;

    event Tap(address indexed player, bool indexed isBull, uint256 amountIn,
              uint256 amountOut, int256 ballBps, uint256 indexed matchId);
    event Goal(bool bullsScored, uint256 indexed matchId, uint32 goalsBulls, uint32 goalsBears);
    event MatchStart(uint256 indexed matchId, uint64 startTs, uint64 endTs);
    event MatchEnd(uint256 indexed matchId, int8 winner, uint256 pot);
    event Claimed(uint256 indexed matchId, address indexed who, uint256 payout);
    event Seeded(address indexed who, uint256 ethIn, uint256 pongIn);

    constructor(address _pong) {
        pong = IPongToken(_pong);
        _startMatch(0);
    }

    function _startMatch(uint256 carryPot) internal {
        matchId += 1;
        Match storage m = matches[matchId];
        m.startTs = uint64(block.timestamp);
        m.endTs = uint64(block.timestamp + MATCH_SECONDS);
        m.pot = carryPot;
        emit MatchStart(matchId, m.startTs, m.endTs);
    }

    function seed(uint256 pongAmount) external payable {
        require(msg.value >= MIN_SEED, "min seed");
        require(pong.transferFrom(msg.sender, address(this), pongAmount), "transfer");
        if (reserveEth == 0) anchor = (msg.value * 1e18) / pongAmount;
        reserveEth += msg.value;
        reservePong += pongAmount;
        emit Seeded(msg.sender, msg.value, pongAmount);
    }

    function price() public view returns (uint256) {
        if (reservePong == 0) return 0;
        return (reserveEth * 1e18) / reservePong;
    }

    function ballBps() public view returns (int256) {
        uint256 p = price();
        if (anchor == 0 || p == 0) return 0;
        return (int256(p) * 10_000) / int256(anchor) - 10_000;
    }

    /// Current match view for the UI.
    function matchState()
        external
        view
        returns (uint256 id, uint64 startTs, uint64 endTs, uint32 gBull, uint32 gBear,
                 uint256 pot, bool finalized, int8 winner, int256 ball, uint64 nowTs)
    {
        Match storage m = matches[matchId];
        return (matchId, m.startTs, m.endTs, m.goalsBulls, m.goalsBears, m.pot,
                m.finalized, m.winner, ballBps(), uint64(block.timestamp));
    }

    function _maybeNewMatch() internal {
        Match storage m = matches[matchId];
        if (block.timestamp > m.endTs && !m.finalized) _finalize();
        if (matches[matchId].finalized)
            _startMatch(matches[matchId].winner == 0 ? matches[matchId].pot : 0);
    }

    /// Permissionless match settlement. Tie -> pot rolls into the next match.
    function finalize() external {
        Match storage m = matches[matchId];
        require(block.timestamp > m.endTs, "match live");
        require(!m.finalized, "done");
        _finalize();
        _startMatch(matches[matchId].winner == 0 ? matches[matchId].pot : 0);
    }

    function _finalize() internal {
        Match storage m = matches[matchId];
        m.finalized = true;
        if (m.goalsBulls > m.goalsBears) m.winner = 1;
        else if (m.goalsBears > m.goalsBulls) m.winner = 2;
        else m.winner = 0; // tie: pot rolls
        emit MatchEnd(matchId, m.winner, m.pot);
    }

    function tapBull(uint256 minOut) external payable returns (uint256 out) {
        require(msg.value > 0, "no eth");
        _maybeNewMatch();
        uint256 fee = (msg.value * PROTOCOL_FEE_BPS) / 10_000;
        uint256 inEff = ((msg.value - fee) * (10_000 - FEE_BPS)) / 10_000;
        out = (reservePong * inEff) / (reserveEth + inEff);
        require(out >= minOut && out < reservePong, "slippage");
        reserveEth += msg.value - fee;    // protocol fee stays in-contract, backing the pot
        reservePong -= out;
        require(pong.transfer(msg.sender, out), "transfer");
        _afterTap(msg.sender, true, msg.value, out, fee);
    }

    function tapBear(uint256 amountIn, uint256 minOut) external returns (uint256 out) {
        require(amountIn > 0, "no pong");
        _maybeNewMatch();
        require(pong.transferFrom(msg.sender, address(this), amountIn), "transfer");
        uint256 inEff = (amountIn * (10_000 - FEE_BPS)) / 10_000;
        out = (reserveEth * inEff) / (reservePong + inEff);
        uint256 fee = (out * PROTOCOL_FEE_BPS) / 10_000;
        uint256 payout = out - fee;
        require(payout >= minOut && out < reserveEth, "slippage");
        reservePong += amountIn;
        reserveEth -= out;
        (bool ok,) = msg.sender.call{value: payout}("");
        require(ok, "eth send");
        _afterTap(msg.sender, false, amountIn, payout, fee);
    }

    function _afterTap(address player, bool isBull, uint256 in_, uint256 out_, uint256 fee)
        internal
    {
        totalTaps += 1;
        Match storage m = matches[matchId];
        m.pot += fee;
        uint8 team = isBull ? 1 : 2;
        uint256 vol = isBull ? in_ : out_;   // ETH volume both directions
        if (team == 1) m.volBulls += vol; else m.volBears += vol;
        contribution[matchId][team][player] += vol;

        int256 ball = ballBps();
        emit Tap(player, isBull, in_, out_, ball, matchId);
        if (ball >= int256(GOAL_BPS)) {
            m.goalsBulls += 1;
            scoreBulls += 1;
            anchor = price();
            emit Goal(true, matchId, m.goalsBulls, m.goalsBears);
        } else if (ball <= -int256(GOAL_BPS)) {
            m.goalsBears += 1;
            scoreBears += 1;
            anchor = price();
            emit Goal(false, matchId, m.goalsBulls, m.goalsBears);
        }
    }

    /// Winners claim pro-rata to their ETH-volume contribution on the winning team.
    function claim(uint256 id) external {
        Match storage m = matches[id];
        require(m.finalized, "not finalized");
        require(m.winner != 0, "tie - pot rolled");
        require(!claimed[id][msg.sender], "claimed");
        uint256 c = contribution[id][uint8(m.winner)][msg.sender];
        require(c > 0, "no contribution");
        claimed[id][msg.sender] = true;
        uint256 teamVol = m.winner == 1 ? m.volBulls : m.volBears;
        uint256 payout = teamVol > 0 ? (m.pot * c) / teamVol : 0;
        emit Claimed(id, msg.sender, payout);
        if (payout > 0) {
            (bool ok,) = msg.sender.call{value: payout}("");
            require(ok, "eth send");
        }
    }

    receive() external payable {}
}
