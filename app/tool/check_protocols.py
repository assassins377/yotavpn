#!/usr/bin/env python3
"""Exercise YotaVPN's real Linux daemon with local peers in a fresh network namespace."""

import argparse
from contextlib import contextmanager, ExitStack
import http.client
import http.server
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time

# Documentation addresses on lo. 127.0.0.1 as the destination would trigger
# the client's built-in direct route for private networks.
TARGET = "203.0.113.10"
PEER = "203.0.113.11"
UUID = "11111111-2222-4333-8444-555555555555"
PASSWORD = "local-test"
SERVER_PORT = 18443
TLS_PORT = 19443
MIXED = ("127.0.0.1", 2080)
SIZE = 128 * 1024


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def prepare_network():
    check(socket.if_nameindex() == [(1, "lo")], "Run in a new network namespace with only lo")
    check(not json.loads(subprocess.check_output(["ip", "-j", "addr", "show", "lo"]))[0]["addr_info"],
          "Expected an unconfigured loopback in a fresh namespace")
    subprocess.run(["ip", "link", "set", "lo", "up"], check=True)
    for address in [TARGET, PEER]:
        subprocess.run(["ip", "addr", "add", address + "/32", "dev", "lo"], check=True)


@contextmanager
def process(args, root):
    root.mkdir(exist_ok=True)
    env = dict(os.environ, HOME=str(root), XDG_RUNTIME_DIR=str(root),
               XDG_STATE_HOME=str(root), SSL_CERT_FILE=str(root.parent / "cert.pem"))
    with (root / "process.log").open("w") as log, subprocess.Popen(
            args, cwd=root, env=env, stdout=log, stderr=subprocess.STDOUT) as proc:
        try:
            yield proc
        except Exception:
            print((root / "process.log").read_text(errors="replace")[-1600:], file=sys.stderr)
            raise
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise


@contextmanager
def daemon(binary, root):
    with process([binary, "run"], root) as proc, socket.socket(socket.AF_UNIX) as link:
        link.settimeout(8)
        deadline = time.monotonic() + 8
        while True:
            try:
                link.connect(str(root / "yotavpn/control.sock"))
                break
            except (FileNotFoundError, ConnectionRefusedError):
                check(proc.poll() is None and time.monotonic() < deadline, "Daemon not ready")
                time.sleep(0.02)
        with link.makefile("rb") as stream:
            seq = 0

            def call(method, **params):
                nonlocal seq
                seq += 1
                request = dict(id=seq, method=method, params=params)
                link.sendall(json.dumps(request).encode() + b"\n")
                while True:
                    line = stream.readline()
                    check(line, "Lost daemon connection")
                    result = json.loads(line)
                    if result.get("id") != seq:
                        continue
                    check("result" in result, result.get("error"))
                    return result["result"]

            hello = call("hello", proto=1)
            check(hello["state"] == "stopped", "Unexpected live session")
            if root.name == "client":
                print("Client:", hello["daemon"], hello["coreFork"], flush=True)
            yield call


def inbound(kind, root):
    options = dict(type=kind, listen="127.0.0.1", listen_port=SERVER_PORT)
    if kind == "shadowsocks":
        options.update(method="aes-128-gcm", password=PASSWORD)
    else:
        user = {}
        if kind in ("vless", "vmess", "tuic"):
            user["uuid"] = UUID
        if kind in ("tuic", "trojan", "hysteria2"):
            user["password"] = PASSWORD
        options["users"] = [user]
        options["tls"] = dict(enabled=True, certificate_path=str(root / "cert.pem"),
                              key_path=str(root / "key.pem"))
        if kind in ("hysteria2", "tuic"):
            options["tls"]["alpn"] = ["h3"]
    return dict(log=dict(level="warn"), inbounds=[options],
                outbounds=[dict(type="direct", inet4_bind_address=PEER)])


def wait_listener(proc, port):
    # A probe connection would start a REALITY handshake.
    deadline = time.monotonic() + 6
    while proc.poll() is None and time.monotonic() < deadline:
        for line in Path("/proc/net/tcp").read_text().splitlines()[1:]:
            fields = line.split()
            if fields[1] == f"0100007F:{port:04X}" and fields[3] == "0A":
                return
        time.sleep(0.03)
    raise RuntimeError(f"Local listener on {port} not ready")


@contextmanager
def xray_server(binary, root, port, private_key):
    tls = dict(alpn=["h2"], certificates=[dict(certificateFile=str(root / "cert.pem"),
                                               keyFile=str(root / "key.pem"))])
    stream = dict(network="xhttp", security="tls", tlsSettings=tls,
                  xhttpSettings=dict(path="/test", mode="auto"))
    entry = dict(listen="127.0.0.1", port=SERVER_PORT, protocol="vless",
                 settings=dict(clients=[dict(id=UUID)], decryption="none"), streamSettings=stream)
    entries = [entry]
    if private_key:
        # A separate TLS listener serves as the local REALITY target.
        target = dict(entry, port=TLS_PORT, settings=dict(clients=[], decryption="none"),
                      streamSettings=dict(stream, xhttpSettings=dict(path="/target")))
        entries.append(target)
        entry["streamSettings"] = dict(network="xhttp", security="reality", xhttpSettings=stream["xhttpSettings"],
                                       realitySettings=dict(target=f"127.0.0.1:{TLS_PORT}", serverNames=["vpn.test"],
                                                            privateKey=private_key, shortIds=["0123456789abcdef"]))
    # Xray treats TEST-NET as reserved. Only allow the local test listener.
    policy = [dict(action="allow", ip=[TARGET + "/32"], port=port, network="tcp,udp"), dict(action="block")]
    config = dict(log=dict(loglevel="info"), inbounds=entries,
                  outbounds=[dict(protocol="freedom", sendThrough=PEER, settings=dict(firewall=policy))])
    path = root / "xray.json"
    path.write_text(json.dumps(config))
    with process([binary, "run", "-c", path], root / "xray") as proc:
        wait_listener(proc, SERVER_PORT)
        if private_key:
            wait_listener(proc, TLS_PORT)
            ctx = ssl.create_default_context(cafile=str(root / "cert.pem"))
            ctx.minimum_version = ssl.TLSVersion.TLSv1_3
            ctx.set_alpn_protocols(["h2"])
            with socket.create_connection(("127.0.0.1", TLS_PORT), timeout=3) as sock:
                with ctx.wrap_socket(sock, server_hostname="vpn.test") as tls_socket:
                    check(tls_socket.selected_alpn_protocol() == "h2", "TLS target not ready")
        yield


class Echo(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.connection.settimeout(5)
        body = self.rfile.read(int(self.headers["Content-Length"]))
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body[::-1])

    def log_message(self, *_):
        pass


class Target(http.server.ThreadingHTTPServer):
    def get_request(self):
        link, remote = super().get_request()
        self.sources.append(remote[0])
        return link, remote


def transfer(dst, proxy, size, timeout=7, *, offline=False):
    data = os.urandom(size)
    conn = http.client.HTTPConnection(*proxy, timeout=timeout)
    try:
        conn.request("POST", f"http://{TARGET}:{dst.server_port}/echo", body=data)
        response = conn.getresponse()
        check(response.status == 200 or offline, f"HTTP status {response.status}")
        return response.status == 200 and response.read() == data[::-1]
    finally:
        conn.close()


def udp_transfer(dst, *, offline=False):
    # SOCKS5 UDP ASSOCIATE on the same mixed inbound used for HTTP.
    with socket.create_connection(MIXED, timeout=4) as control, \
            control.makefile("rb") as stream, \
            socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender, \
            socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as receiver:
        sender.bind(("127.0.0.1", 0))
        receiver.bind(dst.server_address)
        sender.settimeout(4)
        receiver.settimeout(4)
        control.sendall(b"\x05\x01\x00")
        check(stream.read(2) == b"\x05\x00", "SOCKS greeting failed")
        control.sendall(b"\x05\x03\x00\x01" + bytes(6))
        reply = stream.read(10)
        check(len(reply) == 10 and reply[:4] == b"\x05\x00\x00\x01", f"UDP ASSOCIATE failed: {reply!r}")
        relay = (MIXED[0], int.from_bytes(reply[-2:], "big"))
        header = b"\x00\x00\x00\x01" + socket.inet_aton(TARGET) + dst.server_port.to_bytes(2, "big")
        body = os.urandom(1024)
        sender.sendto(header + body, relay)
        if offline:
            receiver.settimeout(1)
            try:
                receiver.recvfrom(65535)
            except socket.timeout:
                return
            raise RuntimeError("UDP reached the target after server shutdown")
        request, remote = receiver.recvfrom(65535)
        check(remote[0] == PEER and request == body, f"Unexpected UDP request from {remote}")
        receiver.sendto(request[::-1], remote)
        response, origin = sender.recvfrom(65535)
        check(origin == relay and response == header + body[::-1], f"Invalid UDP reply from {origin}")


def exercise(client, server, dst, kind, config, xray, root, private_key):
    start = time.monotonic()
    with ExitStack() as stack:
        if kind.startswith("xhttp-"):
            _, security, mode = kind.split("-", 2)
            proxy = next(item for item in config["outbounds"] if item.get("tag") == "proxy")
            transport = proxy["transport"]
            check(transport["type"] == "xhttp" and transport["mode"] == mode, "Wrong XHTTP mode")
            check(bool(proxy["tls"].get("reality", {}).get("enabled")) == (security == "reality"),
                  "Wrong XHTTP security")
            key = private_key if security == "reality" else None
            stack.enter_context(xray_server(xray, root, dst.server_port, key))
        else:
            check(server("start", config=inbound(kind, root))["state"] == "running", "Peer start failed")

            def stop_peer():
                check(server("stop")["state"] == "stopped", "Peer did not stop")

            stack.callback(stop_peer)
        check(client("start", config=config)["state"] == "running", "Client start failed")
        dst.sources.clear()
        check(transfer(dst, MIXED, SIZE), "Invalid response")
        check(dst.sources == [PEER], f"Unexpected path: {dst.sources}")
        udp_transfer(dst)
    # Reconnect through the same still-running client with its server offline.
    check(dst.sources == [PEER], f"Unexpected TCP connections: {dst.sources}")
    check(client("status")["state"] == "running", "Client stopped prematurely")
    try:
        delivered = transfer(dst, MIXED, 64, timeout=2, offline=True)
    except (OSError, http.client.HTTPException):
        delivered = False
    udp_transfer(dst, offline=True)
    check(client("status")["state"] == "running", "Client stopped after request")
    check(not delivered, "Unexpected delivery without a server")
    check(client("stop")["state"] == "stopped", "Client did not stop")
    check(dst.sources == [PEER], "Target reached after server shutdown")
    print(f"{kind}: OK TCP {SIZE} B, UDP 1024 B each way, source={PEER}, "
          f"offline=no delivery, {time.monotonic()-start:.2f}s", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("daemon", type=Path)
    parser.add_argument("--xray", type=Path, help="Local Xray binary for XHTTP with TLS and REALITY")
    args = parser.parse_args()
    binary = args.daemon.resolve(strict=True)
    xray = args.xray.resolve(strict=True) if args.xray else None
    prepare_network()
    generate = ["dart", "tool/protocol_samples.dart"]
    private_key = None
    if xray:
        keys = subprocess.check_output([xray, "x25519"], text=True)
        pair = dict(line.split(": ", 1) for line in keys.splitlines() if ": " in line)
        private_key = pair["PrivateKey"]
        generate.append(pair["Password (PublicKey)"])
    else:
        print("SKIP XHTTP with TLS and REALITY: pass --xray", flush=True)
    samples = json.loads(subprocess.check_output(generate, cwd=Path(__file__).resolve().parents[1]))
    expected = {"vless", "vmess", "trojan", "hysteria2", "tuic", "shadowsocks"}
    for security in (["tls", "reality"] if xray else ["tls"]):
        expected.update(f"xhttp-{security}-{mode}" for mode in ("auto", "packet-up", "stream-up", "stream-one"))
    check(samples.keys() == expected, "Unexpected set of test profiles")
    failed = []
    with tempfile.TemporaryDirectory() as temp, Target((TARGET, 0), Echo) as dst:
        root = Path(temp)
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                        "-nodes", "-days", "1", "-subj", "/CN=vpn.test", "-addext", "subjectAltName=DNS:vpn.test",
                        "-keyout", "key.pem", "-out", "cert.pem"], cwd=root, check=True, stdout=subprocess.DEVNULL)
        dst.sources = []
        threading.Thread(target=dst.serve_forever, daemon=True).start()
        try:
            check(transfer(dst, dst.server_address, 32) and dst.sources == [TARGET],
                  f"Direct control failed: {dst.sources}")
            with daemon(binary, root / "client") as client, daemon(binary, root / "peer") as server:
                for kind, config in samples.items():
                    if kind.startswith("xhttp-") and not xray:
                        continue
                    try:
                        exercise(client, server, dst, kind, config, xray, root, private_key)
                    except Exception as exc:
                        print(f"{kind}: FAIL {exc!r}", flush=True)
                        print((root / "client/process.log").read_text(errors="replace")[-1600:], file=sys.stderr)
                        failed.append(kind)
                        client("stop")
        finally:
            dst.shutdown()
    if failed:
        raise SystemExit("Failed: " + ", ".join(failed))


if __name__ == "__main__":
    main()
