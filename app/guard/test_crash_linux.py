"""Integration test for CI. Only run inside a fresh network and mount namespace."""
import json
import os
from pathlib import Path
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
    proc = subprocess.Popen([sys.argv[1], "run"], env={**os.environ, "XDG_RUNTIME_DIR": directory})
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


def probe():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        try:
            sock.sendto(b"probe", ("198.51.100.10", 12345))
        except PermissionError:
            return False
    return True


def main():
    if os.readlink("/proc/self/ns/net") == os.readlink("/proc/1/ns/net") or socket.if_nameindex() != [(1, "lo")]:
        raise RuntimeError("expected an empty private network namespace")
    command("ip", "link", "set", "lo", "up")
    command("ip", "link", "add", "wan0", "type", "dummy")
    command("ip", "addr", "add", "192.0.2.2/24", "dev", "wan0")
    command("ip", "link", "set", "wan0", "up")
    command("ip", "route", "add", "default", "dev", "wan0")
    command("ip", "rule", "add", "priority", "123", "lookup", "123")
    before = policy()
    assert probe()
    with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
        proc, call = daemon(stack, directory)
        config = {"inbounds": [{"type": "tun", "address": ["172.19.0.1/30"],
                                 "auto_route": True, "strict_route": True, "stack": "system"}],
                  "outbounds": [{"type": "direct"}], "route": {"auto_detect_interface": True}}
        assert call(2, "start", {"config": config})["state"] == "running"
        assert "17442" in policy()[0]
        guard = subprocess.Popen([sys.executable, "-I", sys.argv[2], "--ui", "192.0.2.1", "443"],
                                 stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        stack.callback(guard.wait, 5)
        stack.callback(guard.kill)
        assert guard.stdout.readline().strip() == "LOCKED"
        proc.kill()
        proc.wait(5)
        for _ in range(100):
            if "yotavpn0" not in dict(socket.if_nameindex()).values():
                break
            time.sleep(.05)
        daemon(stack, directory)
        assert policy() == before, policy()
        assert "dev wan0" in command("ip", "route", "get", "198.51.100.10")
        assert not probe(), "guard allowed direct traffic after crash"
        guard.stdin.close()
        assert guard.wait(5) == 0
        assert probe(), "network unavailable after unlock"
        print("PASS: daemon recovery, guard retention and explicit unlock")


if __name__ == "__main__":
    main()
