# nixos-intel-gpu-metrics

Intel GPU load as Prometheus metrics on NixOS, for node_exporter's textfile collector.

node_exporter has no collector for Intel engine load (its `drm` collector reads amdgpu only), and nixpkgs packages no Intel GPU exporter. This module runs `intel_gpu_top -J` from igt-gpu-tools for good and turns each sample into a `.prom` file, written atomically. It covers engines, clock, RC6, power and memory bandwidth, and it adds load and memory per process name.

Scope: GPUs on the **i915** driver, whatever intel_gpu_top supports there; only an integrated Iris Xe is tested. intel_gpu_top rejects devices on the newer **xe** driver, so those are not covered.

Tested with intel-gpu-tools 2.3 on an Alder Lake Iris Xe (nixpkgs 26.05).

## Metrics

All names start with `metricPrefix` (default `intel_gpu_`).

| Metric | Labels | Meaning |
|---|---|---|
| `engine_busy_ratio` | `engine` | share of the period the engine was busy, 0–1 (Render/3D, Video, VideoEnhance, Blitter, ...) |
| `engine_wait_ratio` | `engine` | share of the period it waited on a semaphore or event, 0–1 |
| `frequency_hertz` | `type` | GPU clock, `requested` and `actual` |
| `rc6_ratio` | | share of the period in the RC6 power-saving state, 0–1 |
| `power_watts` | `domain` | `gpu` and `package` (RAPL) |
| `interrupts_per_second` | | GPU interrupts |
| `imc_bandwidth_bytes_per_second` | `direction` | memory controller `reads`/`writes`, where the uncore PMU offers it |
| `client_busy_ratio` | `name`, `engine` | engine load per process name, summed over its clients (0–1 per client) |
| `client_memory_resident_bytes` | `name` | GPU buffers in system RAM per process name |
| `last_sample_timestamp_seconds` | | time of the last sample; stale means the bridge is down |

Names and units follow the [Prometheus naming conventions](https://prometheus.io/docs/practices/naming/): intel_gpu_top's percent, MHz and MiB/s are converted to ratios, hertz and bytes per second. Version 0.2.0 renamed them; see [CHANGELOG.md](CHANGELOG.md).

Process names instead of pids keep the series stable across restarts. NixOS wrapper names (`.gunicorn-wrapped`, cut to 15 characters by the kernel) are reduced to the program name.

## Usage

```nix
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  inputs.intel-gpu-metrics.url = "github:tioan/nixos-intel-gpu-metrics/v0.2.0";
  inputs.intel-gpu-metrics.inputs.nixpkgs.follows = "nixpkgs";

  outputs = { nixpkgs, intel-gpu-metrics, ... }: {
    nixosConfigurations.host = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [ intel-gpu-metrics.nixosModules.default ./configuration.nix ];
    };
  };
}
```

```nix
{
  services.intelGpuMetrics.enable = true;

  # node_exporter reads the directory the module writes to.
  services.prometheus.exporters.node = {
    enable = true;
    extraFlags = [ "--collector.textfile.directory=/var/lib/prometheus-node-exporter-text-files" ];
  };
}
```

## Options

| Option | Default | Description |
|---|---|---|
| `services.intelGpuMetrics.enable` | `false` | run the bridge |
| `services.intelGpuMetrics.package` | `pkgs.intel-gpu-tools` | provides `bin/intel_gpu_top` |
| `services.intelGpuMetrics.device` | `null` | `intel_gpu_top -d` filter, e.g. `"drm:/dev/dri/card1"`; `null` takes the first Intel GPU |
| `services.intelGpuMetrics.interval` | `15` | seconds per sample |
| `services.intelGpuMetrics.directory` | `/var/lib/prometheus-node-exporter-text-files` | where `intel-gpu.prom` goes; created at start |
| `services.intelGpuMetrics.metricPrefix` | `"intel_gpu_"` | start of every metric name |

The unit sets its own `ExecStartPre` (create `directory`) with `mkDefault`: a setup that creates the directory its own way can replace it.

## Privileges and sandbox

The unit runs as root, because the per-client list reads `/proc/<pid>/fdinfo` of other services. Everything else is taken away:

- capabilities: only `CAP_PERFMON` (i915 PMU, RAPL, uncore), `CAP_SYS_PTRACE` (read fdinfo of other users; attaching is blocked by the system call filter) and `CAP_DAC_READ_SEARCH` (`/proc/<pid>/fd`)
- system calls: `@system-service` without `@privileged` and `@resources`, plus `perf_event_open`
- devices: only `char-drm`; no network (`PrivateNetwork`); filesystem read-only (`ProtectSystem=strict`) apart from `directory`

## Tests

`nix flake check` runs on x86_64-linux and needs no GPU:

- `checks.<system>.intel-gpu-metrics-parser`: the bridge against a stream recorded from intel_gpu_top 2.3 and a hand-written one with clients (after igt 2.3's JSON output). It feeds samples in pieces, with and without commas between them, checks the result with promtool, tests the prefix, and checks that a malformed object makes the bridge exit instead of blocking. This check also builds on aarch64-darwin.
- `checks.x86_64-linux.intel-gpu-metrics`: a NixOS VM test. A stand-in intel_gpu_top replays the recording. The test checks that the metrics reach node_exporter, that options reach intel_gpu_top, the sandbox and capabilities, that the unit restarts when the pipeline ends, and that stopping it removes the file.

## Licence

MIT, see [LICENSE](LICENSE).
