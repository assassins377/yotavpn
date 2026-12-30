#!/usr/bin/env python3
"""Run the Smart Connect integration test in an empty Linux network namespace."""

import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import subprocess
import tempfile
import time

from check_protocols import prepare_network, process


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("daemon", type=Path)
    parser.add_argument("--poll", action="store_true", help="Wait for the real health timers")
    args = parser.parse_args()
    binary = args.daemon.resolve(strict=True)
    prepare_network()
    for address in ("203.0.113.12", "203.0.113.13"):
        subprocess.run(["ip", "addr", "add", address + "/32", "dev", "lo"], check=True)

    with tempfile.TemporaryDirectory() as temp, ExitStack() as stack:
        subprocess.run([
            "openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
            "-nodes", "-days", "1", "-subj", "/CN=smart.test", "-addext", "subjectAltName=IP:203.0.113.10",
            "-keyout", "key.pem", "-out", "cert.pem",
        ], cwd=temp, check=True)

        def launch(name):
            root = Path(temp) / name
            proc = stack.enter_context(process([binary, "run"], root))
            deadline = time.monotonic() + 6
            while not (root / "yotavpn/control.sock").is_socket():
                if proc.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError(f"{name} daemon not ready")
                time.sleep(0.02)
            return proc

        for name in ("primary", "reserve", "other"):
            launch(name)
        client = launch("client")
        crash = Path(temp) / "crash"
        with subprocess.Popen(
            ["flutter", "test", "--no-pub", "-r", "expanded", "test/smart_connect_live_test.dart"],
            cwd=Path(__file__).resolve().parents[1],
            env=dict(os.environ, YOTA_SMART_DIR=temp, YOTA_SMART_POLL=str(int(args.poll))),
        ) as test:
            deadline = time.monotonic() + 180
            try:
                while test.poll() is None:
                    if time.monotonic() >= deadline:
                        raise TimeoutError("Flutter test timed out")
                    if crash.exists():
                        # Only the client process created here can be killed.
                        client.kill()
                        client.wait(timeout=4)
                        crash.unlink()
                        client = launch("client")
                    time.sleep(0.01)
            finally:
                if test.poll() is None:
                    test.kill()
            if test.returncode:
                raise SystemExit(test.returncode)


if __name__ == "__main__":
    main()
