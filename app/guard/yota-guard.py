#!/usr/bin/python3 -I
"""Opt-in local console guard. Never execute strings supplied by a profile."""
import ipaddress
import json
import os
import shutil
import select
import signal
import subprocess
import sys
from pathlib import Path

TABLE = "yotavpn_guard_v1"
TUN = "yotavpn0"  # core/internal/tunlease, both daemon and standalone helper
PATH = "/usr/sbin:/usr/bin:/sbin:/bin"


def rules(address, port, index):
    ip = ipaddress.IPv4Address(address)
    if ip.is_multicast or ip.is_loopback or ip.is_unspecified or int(ip) == 0xffffffff:
        raise ValueError("Expected a unicast server IPv4 address")
    if type(port) is not int or not 1 <= port <= 65535 or type(index) is not int or index <= 1:
        raise ValueError("Invalid port or interface index")
    return f"""create table inet {TABLE}
add chain inet {TABLE} output {{ type filter hook output priority 10; policy drop; }}
add rule inet {TABLE} output oifname "lo" accept
add rule inet {TABLE} output meta oif {index} meta oifname "{TUN}" accept
add rule inet {TABLE} output ip daddr {ip} tcp dport {port} accept
add rule inet {TABLE} output ip daddr {ip} udp dport {port} accept
add rule inet {TABLE} output meta nfproto ipv4 udp sport 68 udp dport 67 accept
add rule inet {TABLE} output meta nfproto ipv6 udp sport 546 udp dport 547 accept
add rule inet {TABLE} output icmpv6 type {{ nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert }} accept
"""


def tool(name):
    path = shutil.which(name, path=PATH)
    if not path:
        raise ValueError(f"{name} is required")
    return path


def tunnel():
    devices = json.loads(subprocess.check_output([tool("ip"), "-j", "-4", "addr", "show", "up"]))
    matches = [d for d in devices if any(a.get("local") == "172.19.0.1" and a.get("prefixlen") == 30
                                         for a in d["addr_info"])]
    if len(matches) != 1:
        raise ValueError("Connect YotaVPN TUN first (expected one 172.19.0.1/30)")
    dev = matches[0]
    if dev["ifname"] != TUN:
        raise ValueError("Expected the YotaVPN interface yotavpn0")
    flags = Path("/sys/class/net") / dev["ifname"] / "tun_flags"
    if not int(flags.read_text(), 0) & 1:
        raise ValueError("Expected a TUN device")
    return dev["ifindex"]


def main(args):
    if args == ["--self-test"]:
        print(rules("192.0.2.1", 443, 7))
        return
    ui = len(args) == 3 and args[0] == "--ui"
    if ui:
        args = args[1:]
    if len(args) != 2 or (not ui and not sys.stdin.isatty()) or os.geteuid() != 0:
        raise ValueError("Usage in a local root terminal: yota-guard.py SERVER_IPV4 PORT")
    nft = tool("nft")
    index = tunnel()
    batch = rules(args[0], int(args[1]), index)
    if not ui:
        print(batch)
        print("System-wide block. No remote sessions. Emergency recovery: nft delete table inet", TABLE)
    if not ui and input("Type LOCK to arm, then Enter to unlock: ") != "LOCK":
        return
    if ui and select.select([sys.stdin], [], [], 0)[0]:
        return  # The window cancelled while the authorization prompt was open.
    if tunnel() != index:
        raise ValueError("TUN changed, retry")
    # Block termination until we know whether this process owns the new table.
    signals = {signal.SIGINT, signal.SIGTERM, signal.SIGHUP}
    def stop(*_):
        raise SystemExit(0)
    for sig in signals:
        signal.signal(sig, stop)
    signal.pthread_sigmask(signal.SIG_BLOCK, signals)
    subprocess.run([nft, "-f", "-"], input=batch, text=True, check=True)
    try:
        signal.pthread_sigmask(signal.SIG_UNBLOCK, signals)
        if ui:
            print("LOCKED", flush=True)
            sys.stdin.readline()
        else:
            input("LOCKED. Keep this terminal open. Press Enter to unlock.")
    finally:
        signal.pthread_sigmask(signal.SIG_BLOCK, signals)
        subprocess.run([nft, "delete", "table", "inet", TABLE], check=True)
        print("Unlocked", flush=True)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, OSError, subprocess.CalledProcessError, EOFError) as error:
        sys.exit(str(error) or "No console input")
