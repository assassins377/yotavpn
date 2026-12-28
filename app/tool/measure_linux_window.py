#!/usr/bin/env python3
"""Compare Linux bundles on a private Xvfb display. Never opens a real profile."""

import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time


def sample(pid):
    proc = Path("/proc") / str(pid)
    fields = (proc / "stat").read_text().rsplit(") ", 1)[1].split()
    cpu = (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")
    rss = int(fields[21]) * os.sysconf("SC_PAGE_SIZE") / 1048576
    return time.monotonic(), cpu, rss


def measure(binary, idle):
    with tempfile.TemporaryDirectory() as home:
        env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home + "/config", XDG_RUNTIME_DIR=home,
                   XDG_DATA_HOME=home + "/data", XDG_CACHE_HOME=home + "/cache",
                   XDG_STATE_HOME=home + "/state", YOTAVPN_LOG_DIR=home + "/log",
                   GDK_BACKEND="x11", GDK_SCALE="1", LIBGL_ALWAYS_SOFTWARE="1")
        start = time.monotonic()
        proc = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL)
        try:
            while time.monotonic() - start < 20 and proc.poll() is None:
                found = subprocess.run(
                    ["xdotool", "search", "--onlyvisible", "--all", "--pid", str(proc.pid), "--name", "^yotavpn$"],
                    capture_output=True, timeout=2,
                )
                if found.returncode == 0:
                    break
                time.sleep(0.01)
            else:
                raise RuntimeError(f"No visible window for {binary}, exit code {proc.poll()}")
            startup = round(1000 * (time.monotonic() - start))
            time.sleep(2)
            before, cpu, rss = sample(proc.pid)
            loaded = "libyotacore.so" in Path(f"/proc/{proc.pid}/maps").read_text()
            time.sleep(idle)
            end, final_cpu, final_rss = sample(proc.pid)
            return dict(window_ms=startup, rss_mib=round(rss, 1), end_rss_mib=round(final_rss, 1),
                        idle_cpu_pct=round(100 * (final_cpu - cpu) / (end - before), 3),
                        core_library=loaded)
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs="+")
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--idle", type=int, default=10)
    args = parser.parse_args()
    if args.rounds < 1 or args.idle < 1:
        parser.error("rounds and idle must be positive")
    data = {str(b.resolve()): [] for b in args.binary}
    for i in range(args.rounds):
        order = list(data)
        if i % 2:
            order.reverse()
        for binary in order:
            row = measure(binary, args.idle)
            data[binary].append(row)
            print(binary, json.dumps(row), flush=True)
    for binary, rows in data.items():
        print(binary, "median", json.dumps({
            key: statistics.median(row[key] for row in rows)
            for key in ("window_ms", "rss_mib", "end_rss_mib", "idle_cpu_pct")
        }))


if __name__ == "__main__":
    main()
