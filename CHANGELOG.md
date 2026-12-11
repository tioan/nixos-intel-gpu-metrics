# Changelog

## v0.2.0 – 2026-12-12

**Breaking:** metric names and units follow the [Prometheus naming conventions](https://prometheus.io/docs/practices/naming/). Values change with the names, so update dashboards and alerts together with the input.

| Before (v0.1.0) | Now | Value |
|---|---|---|
| `intel_gpu_engine_busy_percent` | `intel_gpu_engine_busy_ratio` | ÷ 100 |
| `intel_gpu_engine_wait_percent` | `intel_gpu_engine_wait_ratio` | ÷ 100 |
| `intel_gpu_rc6_percent` | `intel_gpu_rc6_ratio` | ÷ 100 |
| `intel_gpu_client_busy_percent` | `intel_gpu_client_busy_ratio` | ÷ 100 |
| `intel_gpu_frequency_mhz` | `intel_gpu_frequency_hertz` | × 1 000 000 |
| `intel_gpu_imc_bandwidth_mibps` | `intel_gpu_imc_bandwidth_bytes_per_second` | × 1 048 576 |

The prefix is still `metricPrefix`; the other metrics are unchanged. The parser check runs `promtool check metrics` over the bridge's output, as before.

## v0.1.0 – 2026-11-21

First release: intel_gpu_top's JSON stream into node_exporter's textfile collector, sandboxed.
