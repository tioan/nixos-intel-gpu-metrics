"""Drives modules/intel-gpu-metrics.py the way intel_gpu_top does: a stream
on stdin that arrives in pieces and never ends with a closing bracket.

Usage: parser-test.py <bridge.py> <fixtures dir> <work dir> <promtool>

Fixtures:
  idle.json     recorded from intel_gpu_top 2.3 on an idle Iris Xe (i915):
                no commas between the samples, no clients, no imc-bandwidth.
  clients.json  written by hand after igt 2.3's tools/intel_gpu_top.c
                (JSON client output): two clients of one wrapped program,
                one ffmpeg, one client without engine-classes yet, commas
                between the samples; the second sample has no clients.
  clients.prom  expected output after the first sample of clients.json,
                without the timestamp line.
"""

import os
import subprocess
import sys
import time

BRIDGE, FIXTURES, WORK, PROMTOOL = sys.argv[1:5]
TIMESTAMP = "intel_gpu_last_sample_timestamp_seconds "


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def start(out, *prefix):
    return subprocess.Popen(
        [sys.executable, "-I", "-u", BRIDGE, out, *prefix],
        stdin=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )


def wait_for(path, check, what):
    for _ in range(100):
        if os.path.exists(path):
            text = open(path).read()
            if check(text):
                return text
        time.sleep(0.05)
    fail(f"{what}: {path} never matched")


def promtool(path):
    # Format and promtool's lint (HELP, TYPE, naming).
    r = subprocess.run([PROMTOOL, "check", "metrics"], stdin=open(path), capture_output=True, text=True)
    if r.returncode != 0:
        fail(f"promtool rejects {path}: {r.stdout}{r.stderr}")


def samples(name):
    # The fixture split at the top-level object boundaries, so the bridge
    # gets one sample at a time, each in two pieces (cut mid-object).
    text = open(os.path.join(FIXTURES, name)).read()
    parts, depth, start_at = [], 0, 0
    for i, ch in enumerate(text):
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                parts.append(text[start_at : i + 1])
                start_at = i + 1
    parts[-1] += text[start_at:]
    return parts


def feed(proc, part):
    half = len(part) // 2
    proc.stdin.write(part[:half])
    proc.stdin.flush()
    time.sleep(0.1)
    # No newline after the closing brace: intel_gpu_top sends it with the
    # next sample, so a sample must be taken as soon as its "}" arrives.
    proc.stdin.write(part[half:])
    proc.stdin.flush()


def finish(proc, what):
    proc.stdin.close()
    if proc.wait(timeout=10) == 0:
        fail(f"{what}: the bridge must fail when its input ends")


# 1. Recorded idle stream: every sample is taken, the last one stays.
out = os.path.join(WORK, "idle.prom")
proc = start(out)
for i, part in enumerate(samples("idle.json")):
    feed(proc, part)
want = "intel_gpu_power_watts{domain=\"package\"} 8.077997\n"
text = wait_for(out, lambda t: want in t, "idle, last sample")
finish(proc, "idle")
for line in [
    'intel_gpu_engine_busy_percent{engine="Render/3D"} 0.0',
    'intel_gpu_engine_busy_percent{engine="VideoEnhance"} 0.0',
    "intel_gpu_rc6_percent 99.999995",
    'intel_gpu_frequency_mhz{type="actual"} 0.0',
]:
    if line + "\n" not in text:
        fail(f"idle: missing {line!r}")
for absent in ["client_", "imc_bandwidth"]:
    if absent in text:
        fail(f"idle: unexpected {absent} series")
if not os.path.exists(out) or os.path.exists(out + ".tmp"):
    fail("idle: output missing or temporary file left behind")
if oct(os.stat(out).st_mode & 0o777) != "0o644":
    fail("idle: output not 0644")
promtool(out)

# 2. Clients: summed per program name, wrapper names reduced, and gone again
# with the next sample.
out = os.path.join(WORK, "clients.prom")
proc = start(out)
first, second = samples("clients.json")[:2]
feed(proc, first)
text = wait_for(out, lambda t: "client_busy_percent" in t, "clients, first sample")
got = "".join(l for l in text.splitlines(True) if not l.startswith(TIMESTAMP))
expected = open(os.path.join(FIXTURES, "clients.prom")).read()
if got != expected:
    fail(f"clients: output differs from clients.prom:\n{got}")
if TIMESTAMP not in text:
    fail("clients: no timestamp line")
promtool(out)
feed(proc, second)
text = wait_for(out, lambda t: "intel_gpu_rc6_percent 100.0\n" in t, "clients, second sample")
if "client_" in text:
    fail("clients: series of clients that are gone stayed")
finish(proc, "clients")

# 3. Prefix: every name starts with it.
out = os.path.join(WORK, "prefix.prom")
proc = start(out, "igpu_")
feed(proc, samples("clients.json")[0])
text = wait_for(out, lambda t: "igpu_last_sample" in t, "prefix")
finish(proc, "prefix")
names = {l.split("{")[0].split(" ")[0] for l in text.splitlines() if not l.startswith("#")}
bad = sorted(n for n in names if not n.startswith("igpu_"))
if bad:
    fail(f"prefix: names without it: {bad}")

# 4. A malformed object at the head (intel_gpu_top does not escape client
# names) must not block forever: the bridge exits once the backlog passes
# its limit, so systemd restarts the pipeline.
out = os.path.join(WORK, "broken.prom")
proc = start(out)
proc.stdin.write('[\n{"clients": {"1": {"name": "a"b"}}}\n')
try:
    for _ in range(80):
        proc.stdin.write(" " * 16383 + "\n")
    proc.stdin.flush()
except BrokenPipeError:
    pass
try:
    rc = proc.wait(timeout=10)
except subprocess.TimeoutExpired:
    fail("broken: the bridge kept waiting on a malformed head")
if rc == 0 or "unparseable" not in proc.stderr.read():
    fail("broken: expected exit with 'unparseable'")
if os.path.exists(out):
    fail("broken: wrote a file from a malformed sample")

print("intel-gpu-metrics parser: all cases passed")
