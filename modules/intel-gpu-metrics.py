"""Bridge from intel_gpu_top's JSON stream to node_exporter's textfile collector.

intel_gpu_top -J prints one JSON object per sampling period, as the members
of an array that is never closed: "[", then "{...}", "{...}", ... (igt 2.3
prints no commas between them, other versions do; both are read). This
reads the stream incrementally and rewrites the .prom file after every
sample (temporary name + rename, so the collector never sees half a file).
See intel-gpu-metrics.nix for the metric list.

Usage: intel-gpu-metrics.py <out.prom> [metric prefix, default intel_gpu_]
"""

import codecs
import json
import os
import re
import sys
import time

OUT = sys.argv[1]
TMP = OUT + ".tmp"
PREFIX = sys.argv[2] if len(sys.argv) > 2 else "intel_gpu_"
MAX_BACKLOG = 1 << 20  # bytes of unparsed input before giving up

# intel_gpu_top units -> base units.
PERCENT = 0.01
MHZ = 1e6
MIB = 1 << 20

# NixOS wraps many programs, so the comm of the process is ".name-wrapped",
# cut to 15 characters (".gunicorn-wrapp"). Strip both so the label says
# what runs; per-name sums keep the series stable across restarts (a pid
# label would start a new series every time).
WRAPPED = re.compile(r"-w(r(a(p(p(e(d)?)?)?)?)?)?$")


def client_name(name):
    name = name.lstrip(".")
    return WRAPPED.sub("", name) if name else "unknown"


def esc(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def num(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def render(s):
    lines = []

    def family(name, kind, help_text, samples, scale=None):
        # scale converts intel_gpu_top's units (percent, MHz, MiB/s) to the
        # base units Prometheus names call for; rounded to 10 decimals so
        # the float product does not print as 0.6321450799999999.
        samples = [(labels, v if scale is None else round(v * scale, 10))
                   for labels, v in samples if v is not None]
        if not samples:
            return
        name = PREFIX + name
        lines.append(f"# HELP {name} {help_text}")
        lines.append(f"# TYPE {name} {kind}")
        for labels, v in samples:
            lbl = ",".join(f'{k}="{esc(x)}"' for k, x in labels.items())
            # repr, not :g - six digits would cut timestamps and byte counts.
            value = repr(float(v))
            lines.append(f"{name}{{{lbl}}} {value}" if lbl else f"{name} {value}")

    engines = s.get("engines", {})
    family("engine_busy_ratio", "gauge",
           "Share of the sampling period the engine was busy (0-1).",
           [({"engine": e}, num(v.get("busy"))) for e, v in engines.items()], PERCENT)
    family("engine_wait_ratio", "gauge",
           "Share of the sampling period the engine waited on a semaphore or event (0-1).",
           [({"engine": e}, num(v.get("wait"))) for e, v in engines.items()], PERCENT)
    freq = s.get("frequency", {})
    family("frequency_hertz", "gauge", "GPU clock, as requested by the driver and as actually run.",
           [({"type": t}, num(freq.get(t))) for t in ("requested", "actual")], MHZ)
    family("rc6_ratio", "gauge", "Share of the sampling period the GPU spent in the RC6 power-saving state (0-1).",
           [({}, num(s.get("rc6", {}).get("value")))], PERCENT)
    power = s.get("power", {})
    family("power_watts", "gauge", "Power draw of the GPU and of the whole CPU package (RAPL).",
           [({"domain": d.lower()}, num(power.get(d))) for d in ("GPU", "Package")])
    imc = s.get("imc-bandwidth", {})
    family("imc_bandwidth_bytes_per_second", "gauge", "Memory controller bandwidth, whole system.",
           [({"direction": d}, num(imc.get(d))) for d in ("reads", "writes")], MIB)
    family("interrupts_per_second", "gauge", "GPU interrupts per second.",
           [({}, num(s.get("interrupts", {}).get("count")))])

    busy, memory = {}, {}
    for client in s.get("clients", {}).values():
        name = client_name(client.get("name", ""))
        for engine, v in client.get("engine-classes", {}).items():
            b = num(v.get("busy"))
            if b is not None:
                busy[(name, engine)] = busy.get((name, engine), 0.0) + b
        resident = num(client.get("memory", {}).get("system", {}).get("resident"))
        if resident is not None:
            memory[name] = memory.get(name, 0.0) + resident
    family("client_busy_ratio", "gauge",
           "Engine busy share per process name, summed over its GPU clients (0-1 per client).",
           [({"name": n, "engine": e}, v) for (n, e), v in sorted(busy.items())], PERCENT)
    family("client_memory_resident_bytes", "gauge",
           "GPU buffer memory resident in system RAM per process name.",
           [({"name": n}, v) for n, v in sorted(memory.items())])
    family("last_sample_timestamp_seconds", "gauge",
           "Time of the last sample written; stale when the reader has stopped.",
           [({}, time.time())])
    return "\n".join(lines) + "\n"


def write(sample):
    with open(TMP, "w") as f:
        f.write(render(sample))
    os.chmod(TMP, 0o644)
    os.replace(TMP, OUT)


def main():
    decoder = json.JSONDecoder()
    # Whatever has arrived, not lines: intel_gpu_top ends a sample with
    # "\n}" and flushes, and the newline after it only comes with the next
    # sample - reading lines would write every sample one period late.
    # "replace": process names are not guaranteed to be UTF-8.
    text = codecs.getincrementaldecoder("utf-8")("replace")
    buf = ""
    for chunk in iter(lambda: os.read(sys.stdin.fileno(), 65536), b""):
        buf += text.decode(chunk)
        while True:
            buf = buf.lstrip("[, \t\r\n")
            if not buf:
                break
            try:
                sample, end = decoder.raw_decode(buf)
            except json.JSONDecodeError:
                # Usually an incomplete object: wait for more input. A sample
                # is a few kB; far more without a complete object means a
                # malformed one at the head (intel_gpu_top does not escape
                # client names) that would block every later sample - exit
                # so systemd restarts the pipeline.
                if len(buf) > MAX_BACKLOG:
                    sys.exit("intel_gpu_top output unparseable, restarting")
                break
            buf = buf[end:]
            write(sample)
    # intel_gpu_top ended: fail the unit so systemd restarts it.
    sys.exit(1)


if __name__ == "__main__":
    main()
