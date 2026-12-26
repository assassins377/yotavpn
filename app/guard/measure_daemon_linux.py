"""Measure a fresh Linux daemon with no TUN, system proxy or external endpoint.

Run: python3 -I app/guard/measure_daemon_linux.py path/to/yotavpnd
"""
import errno
import os
import runpy
import socket
import sys
import tempfile
import time
from contextlib import ExitStack
from pathlib import Path
from statistics import median


def snapshot(pid):
    process = Path("/proc") / str(pid)
    stat = (process / "stat").read_text().split()
    rss = int((process / "status").read_text().split("VmRSS:")[1].split()[0])
    descriptors = len(list((process / "fd").iterdir()))
    cpu = (int(stat[13]) + int(stat[14])) / os.sysconf("SC_CLK_TCK")
    return rss, descriptors, cpu


def rebind(port):
    """Report asynchronous release separately. A persistent listener fails the run."""
    start = time.monotonic()
    while True:
        try:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1", port))
            return (time.monotonic() - start) * 1000
        except OSError as error:
            if error.errno != errno.EADDRINUSE or time.monotonic() - start >= 1:
                raise
            time.sleep(.001)


def measure():
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_file():
        raise SystemExit("Pass the path to the Linux yotavpnd executable")
    # Use the same private Unix socket, hello and IPC framing as the crash test.
    daemon = runpy.run_path(str(Path(__file__).with_name("test_crash_linux.py")))["daemon"]
    with tempfile.TemporaryDirectory() as work, ExitStack() as stack:
        proc, call = daemon(stack, work)
        print("initial RSS (KiB), FDs, CPU (s):", snapshot(proc.pid))
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        config = {
            "log": {"level": "error"},
            "inbounds": [{"type": "mixed", "listen": "127.0.0.1", "listen_port": port}],
            "outbounds": [{"type": "block"}],
            "experimental": {"clash_api": {"external_controller": "127.0.0.1:0", "secret": os.urandom(24).hex()}},
        }
        times = []
        releases = {"mixed": [], "Clash": []}
        for i in range(100):
            start = time.monotonic()
            result = call(2 + 2 * i, "start", {"config": config})
            ready = time.monotonic()
            assert result["state"] == "running"
            if i == 0:
                cpu = snapshot(proc.pid)[2]
                time.sleep(5)
                print("active idle CPU seconds in 5 s:", round(snapshot(proc.pid)[2] - cpu, 3))
            stopping = time.monotonic()
            stopped = call(3 + 2 * i, "stop", {})
            assert stopped["state"] == "stopped"
            times.append(((ready - start) * 1000, (time.monotonic() - stopping) * 1000))
            releases["mixed"].append(rebind(port))
            releases["Clash"].append(rebind(result["diagnosticsPort"]))
            if i in (0, 9, 49, 99):
                print("stopped", i + 1, snapshot(proc.pid))
        print("median start/stop (ms):", [round(median(v), 2) for v in zip(*times)])
        for name, delays in releases.items():
            print(name, "max rebind (ms):", round(max(delays), 3))
        proc.terminate()
        assert proc.wait(5) == 0
        assert not Path("/proc", str(proc.pid)).exists()
        print("PASS: both ports released after each cycle, daemon exited")


if __name__ == "__main__":
    measure()
