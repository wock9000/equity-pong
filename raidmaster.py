#!/usr/bin/env python3
"""raidmaster.py — the earnings calendar. Steps the mock oracle on a slow
random walk with occasional "earnings surprise" jumps, spawns a boss whenever
the step creates a >=200bp dislocation, and tops up micro-pots while the
deployer can afford them. Testnet theater; on mainnet this role is Chainlink.

Run:  python3 raidmaster.py
Env:  RAIDMASTER_KEY (oracle owner private key), SPONSOR_KEY (spawn caller)
"""
import json, os, random, time, urllib.request

RPC = "https://rpc.testnet.chain.robinhood.com"
ORACLE = "0x195b76ad1b7b81f2f2271b3fc38cb3cdcda0512d"
RAID = "0x28083d07c0ea3f89bbfbd0a6a1121d3b6d937b7f"
ADDR = "0x9BEEB5C2db7e0d869B7fdb23Dd9083f24B6abF4d"
KEY = json.load(open(os.path.expanduser("~/.deepstate-edge/pong_deployer.json")))[0]["private_key"]

def rpc(method, params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(RPC, data=body,
        headers={"content-type": "application/json", "user-agent": "Mozilla/5.0"})
    return json.load(urllib.request.urlopen(req, timeout=30))

def call(to, data):
    return rpc("eth_call", [{"to": to, "data": data}, "latest"]).get("result")

def send(to, data, value=0):
    from eth_account import Account
    from eth_utils import to_checksum_address
    acct = Account.from_key(KEY)
    nonce = int(rpc("eth_getTransactionCount", [ADDR, "pending"])["result"], 16)
    basefee = int(rpc("eth_getBlockByNumber", ["latest", False])["result"]["baseFeePerGas"], 16)
    est = rpc("eth_estimateGas", [{"from": ADDR, "to": to, "data": data, "value": hex(value)}])
    gas = int(est.get("result", hex(200_000)), 16) if "error" not in est else 200_000
    tx = {"to": to_checksum_address(to), "data": data, "value": value, "chainId": 46630,
          "nonce": nonce,
          "gas": int(gas * 1.3), "maxFeePerGas": int(basefee * 1.2), "maxPriorityFeePerGas": 0}
    signed = acct.sign_transaction(tx)
    raw = signed.raw_transaction.hex()
    if not raw.startswith("0x"):
        raw = "0x" + raw
    h = rpc("eth_sendRawTransaction", [raw])
    return h.get("result", h.get("error"))

def main():
    while True:
        try:
            cur = int(call(ORACLE, "0xa035b1fe"), 16)          # price()
            # mostly small drift, sometimes an earnings surprise
            if random.random() < 0.35:
                move = random.uniform(0.03, 0.09) * random.choice([1, -1])   # surprise
            else:
                move = random.uniform(0.005, 0.02) * random.choice([1, -1])  # drift
            new = int(cur * (1 + move))
            print(f"oracle step {cur/1e18:.6f} -> {new/1e18:.6f} ({move:+.1%})", flush=True)
            print("  step tx:", send(ORACLE, "0x3a1cde75" + f"{new:064x}"), flush=True)
            time.sleep(20)
            # spawn if the gap is big enough (selector spawn() = 0x86d1a69f computed below)
            d = int(call(RAID, "0xb3208b26"), 16)              # dislocationBps()
            if d >= 200:
                print(f"  dislocation {d}bp -> spawning boss", flush=True)
                print("  spawn tx:", send(RAID, "0xb547aeda"), flush=True)
                time.sleep(15)
                bal = int(rpc("eth_getBalance", [ADDR, "latest"])["result"], 16)
                if bal > 600_000_000_000_000:   # keep 0.0006 ETH reserve
                    print("  sponsor tx:", send(RAID, "0x77c93662", value=100_000_000_000_000), flush=True)
        except Exception as e:
            print("raidmaster err:", str(e)[:200], flush=True)
        time.sleep(random.uniform(240, 480))

if __name__ == "__main__":
    main()
