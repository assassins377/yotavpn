"""Integration test for CI. Only run inside a fresh network and mount namespace."""
import errno
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import ExitStack


def command(*args):
    return subprocess.check_output(args, text=True)


def policy():
    return [command("ip", family, "rule", "show") for family in ("-4", "-6")]


def daemon(stack, directory):
    proc = subprocess.Popen([sys.argv[1], "run"], env={**os.environ, "XDG_RUNTIME_DIR": directory,
                                               "XDG_CACHE_HOME": directory + "/cache"})
    stack.callback(proc.wait, 5)
    stack.callback(proc.kill)
    peer = stack.enter_context(socket.socket(socket.AF_UNIX))
    peer.settimeout(10)
    for _ in range(100):
        try:
            peer.connect(directory + "/yotavpn/control.sock")
            break
        except (FileNotFoundError, ConnectionRefusedError):
            time.sleep(.05)
    else:
        raise RuntimeError("control socket unavailable")
    stream = stack.enter_context(peer.makefile("rb"))

    def call(number, method, params):
        peer.sendall((json.dumps(dict(id=number, method=method, params=params)) + "\n").encode())
        while True:
            msg = json.loads(stream.readline())
            if msg.get("id") == number:
                assert "result" in msg, msg
                return msg["result"]

    assert call(1, "hello", {"proto": 1})["state"] == "stopped"
    return proc, call


V4 = "198.51.100.10"
V6 = "2001:db8:2::10"
# A query for guard.test. No network outside this namespace is reachable.
QUERY = bytes.fromhex("523401000001000000000000") + b"\x05guard\x04test\x00\x00\x01\x00\x01"


def check_output(allowed):
    for family, host in [(socket.AF_INET, V4), (socket.AF_INET6, V6)]:
        for port in (12345, 53, 853, 443):
            with socket.socket(family, socket.SOCK_DGRAM) as sock:
                try:
                    sock.sendto(QUERY if port == 53 else b"probe", (host, port))
                except PermissionError:
                    assert not allowed, (host, port, "unexpected block")
                else:
                    assert allowed, (host, port, "guard allowed direct traffic")


def check_tunnel():
    with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as sock:
        try:
            sock.sendto(b"probe", (V6, 12345))
        except OSError as error:
            assert error.errno in (errno.ENETUNREACH, errno.EHOSTUNREACH), error
        else:
            raise AssertionError("strict_route allowed IPv6 outside IPv4-only TUN")
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(5)
        sock.sendto(QUERY, (V4, 53))
        answer = sock.recv(2048)
        assert answer[:2] == QUERY[:2] and answer[2] & 128
        assert answer.endswith(socket.inet_aton("203.0.113.42")), answer
    print("PASS: DNS intercepted and IPv6 unreachable in IPv4-only TUN")


def main():
    if os.readlink("/proc/self/ns/net") == os.readlink("/proc/1/ns/net") or socket.if_nameindex() != [(1, "lo")]:
        raise RuntimeError("expected an empty private network namespace")
    command("ip", "link", "set", "lo", "up")
    command("ip", "link", "add", "wan0", "type", "dummy")
    command("ip", "addr", "add", "192.0.2.2/24", "dev", "wan0")
    command("ip", "link", "set", "wan0", "up")
    command("ip", "route", "add", "default", "dev", "wan0")
    command("ip", "rule", "add", "priority", "123", "lookup", "123")
    command("ip", "-6", "addr", "add", "2001:db8:1::2/64", "dev", "wan0", "nodad")
    command("ip", "-6", "route", "add", "default", "dev", "wan0")
    before = policy()
    check_output(True)
    with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
        proc, call = daemon(stack, directory)
        config = {"inbounds": [{"type": "tun", "address": ["172.19.0.1/30"],
                                 "auto_route": True, "strict_route": True, "stack": "system"}],
                  "outbounds": [{"type": "direct"}],
                  "dns": {"rules": [{"domain": "guard.test", "action": "predefined",
                                     "answer": ["guard.test. 60 IN A 203.0.113.42"]}]},
                  "route": {"auto_detect_interface": True,
                            "rules": [{"port": 53, "action": "hijack-dns"}]}}
        assert call(2, "start", {"config": config})["state"] == "running"
        assert "17442" in policy()[0]
        check_tunnel()
        guard = subprocess.Popen([sys.executable, "-I", sys.argv[2], "--ui", "192.0.2.1", "443"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        stack.callback(guard.wait, 5)
        stack.callback(guard.kill)
        assert guard.stdout.readline().strip() == "LOCKED"
        old_index = socket.if_nametoindex("yotavpn0")
        proc.kill()
        proc.wait(5)
        for _ in range(100):
            if "yotavpn0" not in dict(socket.if_nameindex()).values():
                break
            time.sleep(.05)
        assert "yotavpn0" not in dict(socket.if_nameindex()).values()
        assert guard.poll() is None
        daemon(stack, directory)
        assert policy() == before, policy()
        assert "dev wan0" in command("ip", "route", "get", "198.51.100.10")
        check_output(False)
        # Reuse the old numeric index on a different link after the TUN died.
        # Neither plain DNS nor encrypted DNS should be allowed there.
        command("ip", "link", "add", "name", "replacement", "index", str(old_index), "type", "dummy")
        command("ip", "addr", "add", "203.0.113.1/24", "dev", "replacement")
        command("ip", "link", "set", "replacement", "up")
        command("ip", "route", "add", V4 + "/32", "dev", "replacement")
        assert "dev replacement" in command("ip", "route", "get", V4)
        check_output(False)
        guard.stdin.close()
        assert guard.wait(5) == 0
        check_output(True)
        print("PASS: daemon recovery, guard retention and explicit unlock")


if __name__ == "__main__":
    main()
