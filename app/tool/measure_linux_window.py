#!/usr/bin/env python3
"""Compare Linux bundles on a private Xvfb display. Never opens a real profile."""

import argparse
import json
import os
import re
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


def memory_breakdown(pid):
    """Linux process memory, in MiB. Never print mapping paths or addresses."""
    with (Path("/proc") / str(pid) / "smaps").open(errors="replace") as source:
        return summarize_mappings(source)


def summarize_mappings(lines):
    # PSS apportions shared pages. Private pages are already part of RSS.
    values = dict(rss=0, pss=0, private=0, heap=0, anonymous=0,
                  flutter_engine=0, app_aot=0, embedded_core=0, llvm=0, other=0)
    names = {"[heap]": "heap", "": "anonymous", "libflutter_linux_gtk.so": "flutter_engine",
             "libapp.so": "app_aot", "libyotacore.so": "embedded_core"}
    group = "other"
    for line in lines:
        if re.match(r"^[0-9a-f]+-[0-9a-f]+ ", line):
            fields = line.rstrip().split(None, 5)
            name = os.path.basename(fields[5]) if len(fields) == 6 else ""
            group = "llvm" if name.startswith("libLLVM") else names.get(name, "other")
        elif line.startswith("Rss:"):
            size = int(line.split()[1])
            values["rss"] += size
            values[group] += size
        elif line.startswith("Pss:"):
            values["pss"] += int(line.split()[1])
        elif line.startswith(("Private_Clean:", "Private_Dirty:")):
            values["private"] += int(line.split()[1])
    return {key + "_mib": round(value / 1024, 2) for key, value in values.items()}


def measure(binary, idle, memory=False):
    with tempfile.TemporaryDirectory() as home:
        env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home + "/config", XDG_RUNTIME_DIR=home,
                   XDG_DATA_HOME=home + "/data", XDG_CACHE_HOME=home + "/cache",
                   XDG_STATE_HOME=home + "/state", YOTAVPN_LOG_DIR=home + "/log",
                   GDK_BACKEND="x11", GDK_SCALE="1", LIBGL_ALWAYS_SOFTWARE="1")
        prefs = Path(env["XDG_DATA_HOME"]) / "io.yotavpn.yotavpn/shared_preferences.json"
        prefs.parent.mkdir(parents=True)
        prefs.write_text(json.dumps({"flutter.appUpdates.v1": json.dumps({"automatic": False})}))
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
            result = dict(window_ms=startup, rss_mib=round(rss, 1), end_rss_mib=round(final_rss, 1),
                          idle_cpu_pct=round(100 * (final_cpu - cpu) / (end - before), 3),
                          core_library=loaded)
            if memory:
                result["memory"] = memory_breakdown(proc.pid)
            return result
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
    parser.add_argument("--memory", action="store_true", help="read /proc/PID/smaps after each idle interval")
    args = parser.parse_args()
    if args.rounds < 1 or args.idle < 1:
        parser.error("rounds and idle must be positive")
    data = {str(b.resolve()): [] for b in args.binary}
    for i in range(args.rounds):
        order = list(data)
        if i % 2:
            order.reverse()
        for binary in order:
            row = measure(binary, args.idle, args.memory)
            data[binary].append(row)
            print(binary, json.dumps(row), flush=True)
    for binary, rows in data.items():
        print(binary, "median", json.dumps({
            key: statistics.median(row[key] for row in rows)
            for key in ("window_ms", "rss_mib", "end_rss_mib", "idle_cpu_pct")
        }))


if __name__ == "__main__":
    main()
