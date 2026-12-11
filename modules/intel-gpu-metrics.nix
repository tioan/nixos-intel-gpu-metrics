# Load of an Intel GPU (i915 driver) for node_exporter's textfile collector,
# from intel_gpu_top (igt-gpu-tools).
#
# Neither node_exporter nor a packaged exporter covers i915 engine load. The
# one exporter around when this was written (onedr0p/intel-gpu-exporter) is
# archived, carries no license, and reads engine names with a "/0" suffix
# that intel_gpu_top does not print - its busy values would stay 0. So a
# small bridge: intel_gpu_top -J runs for good, one sample every `interval`
# seconds, and intel-gpu-metrics.py rewrites intel-gpu.prom in `directory`
# after each one. Names start with `metricPrefix` (default "intel_gpu_"):
#
#   <prefix>engine_busy_ratio{engine}            Render/3D, Video, VideoEnhance, Blitter, ...
#   <prefix>engine_wait_ratio{engine}
#   <prefix>frequency_hertz{type}                requested / actual
#   <prefix>rc6_ratio                            time in the power-saving state
#   <prefix>power_watts{domain}                  gpu / package (RAPL)
#   <prefix>interrupts_per_second
#   <prefix>imc_bandwidth_bytes_per_second{direction}  only where the uncore PMU offers it
#   <prefix>client_busy_ratio{name,engine}       per process name (an ML server, ffmpeg)
#   <prefix>client_memory_resident_bytes{name}   GPU buffers in system RAM
#   <prefix>last_sample_timestamp_seconds        stale = the bridge is down
#
# Process names, not pids: a pid label would start new series on every
# restart. NixOS wrapper names (".gunicorn-wrapped", cut to 15 characters)
# are reduced to the program name.
#
# The xe driver is not covered: intel_gpu_top rejects xe devices and points
# to gputop instead.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.services.intelGpuMetrics;
  out = "${cfg.directory}/intel-gpu.prom";
in
{
  options.services.intelGpuMetrics = {
    enable = lib.mkEnableOption "Intel GPU load metrics from intel_gpu_top";

    package = lib.mkPackageOption pkgs "intel-gpu-tools" { };

    device = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "drm:/dev/dri/card1";
      description = "intel_gpu_top -d filter; null takes the first Intel GPU.";
    };

    interval = mkOption {
      type = types.ints.positive;
      default = 15;
      description = "Seconds per sample (intel_gpu_top -s).";
    };

    directory = mkOption {
      type = types.str;
      default = "/var/lib/prometheus-node-exporter-text-files";
      description = ''
        Directory node_exporter's textfile collector reads; the metrics go
        to intel-gpu.prom in it. Created at start if missing. The unit can
        write here and nowhere else.
      '';
    };

    metricPrefix = mkOption {
      type = types.str;
      default = "intel_gpu_";
      example = "igpu_";
      description = "Start of every metric name.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.intel-gpu-metrics = {
      description = "Intel GPU load for node_exporter's textfile collector";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-tmpfiles-setup.service" ];
      # One pipeline: intel_gpu_top's samples into the bridge. pipefail so
      # either side ending fails the unit and Restart picks it up again.
      script = ''
        set -o pipefail
        ${cfg.package}/bin/intel_gpu_top -J -s ${toString (cfg.interval * 1000)} \
          ${lib.optionalString (cfg.device != null) "-d ${lib.escapeShellArg cfg.device}"} \
          | ${pkgs.python3}/bin/python3 -u ${./intel-gpu-metrics.py} ${out} ${lib.escapeShellArg cfg.metricPrefix}
      '';
      postStop = "rm -f ${out} ${out}.tmp";
      # Root for the client list, which reads other services'
      # /proc/<pid>/fdinfo; writable is only `directory`. Everything else is
      # taken away: i915's PMU needs CAP_PERFMON and perf_event_open, fdinfo
      # of other users CAP_SYS_PTRACE (read access only, ptrace attach is
      # blocked by the system call filter), CAP_DAC_READ_SEARCH for
      # /proc/<pid>/fd. /proc stays fully visible for the same reason.
      serviceConfig = {
        Restart = "always";
        RestartSec = "30s";
        # "+": as root outside the sandbox, which needs the path to exist.
        # mkDefault: a setup that creates the directory its own way replaces
        # this with its own ExecStartPre.
        ExecStartPre = lib.mkDefault [ "+${pkgs.coreutils}/bin/install -d -m 0755 ${cfg.directory}" ];
        Nice = 10;
        UMask = "0022";

        CapabilityBoundingSet = [
          "CAP_PERFMON"
          "CAP_SYS_PTRACE"
          "CAP_DAC_READ_SEARCH"
        ];
        AmbientCapabilities = [
          "CAP_PERFMON"
          "CAP_SYS_PTRACE"
          "CAP_DAC_READ_SEARCH"
        ];
        NoNewPrivileges = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
          "~@resources"
          "perf_event_open"
        ];
        SystemCallErrorNumber = "EPERM";
        MemoryDenyWriteExecute = true;
        LockPersonality = true;

        ProtectSystem = "strict";
        # "-": a missing directory must not fail the namespace setup.
        ReadWritePaths = [ "-${cfg.directory}" ];
        ProtectHome = true;
        PrivateTmp = true;
        PrivateIPC = true;
        RemoveIPC = true;
        PrivateNetwork = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        PrivateDevices = false;
        DevicePolicy = "closed";
        DeviceAllow = [ "char-drm rw" ];
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
      };
    };
  };
}
