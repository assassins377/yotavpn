#!/usr/bin/env python3
"""Exercise the installed TUN process as an ordinary user in a private network."""

import contextlib
import json
import os
import pwd
import queue
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path


HTTP_FIXTURE = """
from http.server import BaseHTTPRequestHandler, HTTPServer
import sys

class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        body = self.client_address[0].encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)

HTTPServer((sys.argv[1], 18381), Fixture).serve_forever()
"""

DNS_PROBE = r"""
import socket

query = bytes.fromhex("cafe01000001000000000000") + b"\x03vpn\x04test\x00\x00\x01\x00\x01"
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as dns:
    dns.settimeout(5)
    dns.connect(("198.19.0.53", 53))
    dns.send(query)
    answer = dns.recv(512)
assert answer[:2] == query[:2] and answer.endswith(socket.inet_aton("192.0.2.25")), answer.hex()
"""


def ip(*args):
    return subprocess.check_output(("ip", *args), text=True)


@contextlib.contextmanager
def namespace(name):
    ip("netns", "add", name)
    try:
        ip("-n", name, "link", "set", "lo", "up")
        yield name
    finally:
        ip("netns", "delete", name)


def in_namespace(name, *command):
    return ("ip", "netns", "exec", name, *command)


def await_ready(process):
    events = queue.Queue()

    def read_events():
        for line in process.stdout:
            event = json.loads(line)
            print(line.rstrip(), flush=True)
            if event["type"] in ("ready", "error"):
                events.put(event)
        events.put({"type": "error", "message": "Linux TUN exited before readiness"})

    threading.Thread(target=read_events, daemon=True).start()
    event = events.get(timeout=20)
    assert event["type"] == "ready", event
    assert event["version"] == 1 and 0 < event["port"] <= 65535, event
    return event["port"]


def wait_for_listener(network, address, port):
    end = time.monotonic() + 5
    while time.monotonic() < end:
        result = subprocess.run(
            in_namespace(network, sys.executable, "-c",
                         "import socket,sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), .2)",
                         address, str(port)),
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if result.returncode == 0:
            return
        time.sleep(0.1)
    raise RuntimeError(f"Fixture at {address}:{port} did not start")


def wait_for_uplink(client):
    # IPv6 duplicate address detection can add a local fe80:: route after
    # link-up. Take the baseline only once the fixture's address settles.
    deadline = time.monotonic() + 5
    while True:
        addresses = ip("-n", client, "-6", "-o", "addr", "show", "dev", "uplink")
        if "dadfailed" in addresses:
            raise AssertionError(f"IPv6 address conflict on uplink: {addresses}")
        if "tentative" not in addresses:
            return
        if time.monotonic() >= deadline:
            raise AssertionError(f"IPv6 address still tentative on uplink: {addresses}")
        time.sleep(0.05)


def routing_state(client):
    return {
        "IPv4 rules": ip("-n", client, "-4", "rule", "show"),
        "IPv6 rules": ip("-n", client, "-6", "rule", "show"),
        "routes": ip("-n", client, "route", "show", "table", "all"),
    }


def wait_for_cleanup(client, baseline, timeout=2):
    # Process exit and removal of the TUN link need not be visible in the
    # same netlink dump. Never delete or filter a residual link or route.
    start = time.monotonic()
    attempts = 0
    while True:
        attempts += 1
        links = ip("-n", client, "link", "show")
        current = routing_state(client)
        changes = [key for key, value in current.items() if value != baseline[key]]
        elapsed = time.monotonic() - start
        if "yotavpn0" not in links and not changes:
            if attempts > 1:
                print(f"TUN cleanup observed after {elapsed:.3f}s ({attempts} checks)")
            return
        if elapsed >= timeout:
            details = [f"{key} before: {baseline[key]!r}, after: {current[key]!r}" for key in changes]
            if "yotavpn0" in links:
                details.append(f"remaining yotavpn0: {links}")
            raise AssertionError(f"TUN cleanup incomplete after {elapsed:.3f}s: " + "\n".join(details))
        time.sleep(0.05)


def check(helper, yotacheck, username):
    user = pwd.getpwnam(username)
    assert user.pw_uid != 0, "Run the TUN process with a regular desktop UID"
    password = "yotavpn-ci"
    upstream = "198.18.0.1"
    origin = "198.19.0.2"
    client_config = {
        "inbounds": [{
            "type": "tun",
            "address": ["172.19.0.1/30"],
            "stack": "mixed",
            "auto_route": True,
            "strict_route": True,
        }],
        "outbounds": [{
            "type": "shadowsocks",
            "tag": "proxy",
            "server": upstream,
            "server_port": 18380,
            "method": "aes-128-gcm",
            "password": password,
        }],
        "route": {
            "auto_detect_interface": True,
            "final": "proxy",
            "rules": [{"port": 53, "action": "hijack-dns"}],
        },
        "dns": {
            "servers": [{"type": "hosts", "tag": "test-dns", "predefined": {"vpn.test": ["192.0.2.25"]}}],
            "final": "test-dns",
        },
        "experimental": {"clash_api": {"external_controller": "127.0.0.1:0", "secret": password}},
    }
    server_config = {
        "inbounds": [{
            "type": "shadowsocks",
            "listen": upstream,
            "listen_port": 18380,
            "method": "aes-128-gcm",
            "password": password,
        }],
        "outbounds": [{"type": "direct", "inet4_bind_address": upstream}],
    }
    with namespace(f"yota-client-{os.getpid()}") as client, namespace(f"yota-server-{os.getpid()}") as server:
        ip("-n", client, "link", "add", "uplink", "type", "veth", "peer", "name", "peer")
        ip("-n", client, "link", "set", "peer", "netns", server)
        ip("-n", client, "addr", "add", "198.18.0.2/30", "dev", "uplink")
        ip("-n", server, "addr", "add", f"{upstream}/30", "dev", "peer")
        ip("-n", server, "addr", "add", f"{origin}/32", "dev", "lo")
        ip("-n", client, "link", "set", "uplink", "up")
        ip("-n", server, "link", "set", "peer", "up")
        ip("-n", client, "route", "add", "default", "via", upstream)
        wait_for_uplink(client)
        baseline = routing_state(client)

        with tempfile.TemporaryDirectory() as directory, contextlib.ExitStack() as stack:
            config = Path(directory, "server.json")
            config.write_text(json.dumps(server_config))
            for command in [
                (yotacheck, "-c", str(config)),
                (sys.executable, "-c", HTTP_FIXTURE, origin),
            ]:
                server_process = stack.enter_context(subprocess.Popen(in_namespace(server, *command)))
                stack.callback(server_process.terminate)
            wait_for_listener(server, upstream, 18380)
            wait_for_listener(server, origin, 18381)

            command = in_namespace(
                client, "setpriv", "--reuid", str(user.pw_uid), "--regid", str(user.pw_gid),
                "--init-groups", "--reset-env", helper,
            )
            with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as tun:
                try:
                    tun.stdin.write(json.dumps({"version": 1, "config": client_config}) + "\n")
                    tun.stdin.flush()
                    port = await_ready(tun)
                    assert "dev yotavpn0" in ip("-n", client, "route", "get", origin)
                    subprocess.run(in_namespace(
                        client, "curl", "--noproxy", "*", "-fsS", "--max-time", "5",
                        "-H", f"Authorization: Bearer {password}", f"http://127.0.0.1:{port}/version",
                    ), check=True)
                    response = subprocess.check_output(in_namespace(
                        client, "curl", "--noproxy", "*", "-fsS", "--max-time", "5", f"http://{origin}:18381/",
                    ), text=True)
                    # The origin sees the upstream proxy's bind address.
                    assert response == upstream, response
                    subprocess.run(in_namespace(client, sys.executable, "-c", DNS_PROBE), check=True)
                finally:
                    tun.stdin.close()
                    try:
                        assert tun.wait(timeout=8) == 0, "TUN did not shut down cleanly"
                    except subprocess.TimeoutExpired:
                        tun.kill()
                        raise
            wait_for_cleanup(client, baseline)
    print("Linux TUN traffic, DNS and route cleanup verified")


if __name__ == "__main__":
    check(*sys.argv[1:])
