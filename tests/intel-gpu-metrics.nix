# modules/intel-gpu-metrics.nix in a VM without a GPU: a stand-in
# intel_gpu_top (the `package` option) replays a recorded stream, and the
# test checks that the metrics reach node_exporter, that the unit runs with
# the sandbox and capabilities the module promises and cannot write outside
# its directory, that the device filter is passed on, that the pipeline
# failing restarts the unit, and that stopping it removes the file.
{ pkgs }:
let
  dir = "/var/lib/prometheus-node-exporter-text-files";

  # Prints the recorded samples, then stays like the real one does - until
  # /run/fake-gpu-exit exists. Writes its arguments and a probe of the
  # sandbox for the test to read.
  fakePackage = pkgs.writeShellApplication {
    name = "intel_gpu_top";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      echo "$*" > ${dir}/fake-args
      if touch /var/lib/escape 2>/dev/null; then echo yes > ${dir}/fake-escape; else echo no > ${dir}/fake-escape; fi
      cat ${./intel-gpu-metrics/idle.json}
      while [ ! -e /run/fake-gpu-exit ]; do sleep 1; done
    '';
  };
in
pkgs.testers.runNixOSTest {
  name = "intel-gpu-metrics";

  nodes.machine = {
    imports = [ ../modules/intel-gpu-metrics.nix ];

    services.intelGpuMetrics = {
      enable = true;
      package = fakePackage;
      device = "drm:/dev/dri/card0";
      interval = 5;
    };
    services.prometheus.exporters.node = {
      enable = true;
      listenAddress = "127.0.0.1";
      extraFlags = [ "--collector.textfile.directory=${dir}" ];
    };
    environment.systemPackages = [ pkgs.curl ];
  };

  testScript = ''
    machine.wait_for_unit("prometheus-node-exporter.service")
    machine.wait_for_unit("intel-gpu-metrics.service")
    machine.wait_until_succeeds("test -s ${dir}/intel-gpu.prom")

    with subtest("metrics reach node_exporter"):
        # Into a file first: grep -q ending the pipe early fails curl
        # (SIGPIPE) under pipefail.
        scrape = "curl -sf -o /tmp/metrics http://127.0.0.1:9100/metrics"
        machine.wait_until_succeeds(
            f"{scrape} && grep -qx 'intel_gpu_rc6_percent 99.999995' /tmp/metrics", timeout=60
        )
        machine.succeed(
            "grep -qx 'intel_gpu_engine_busy_percent{engine=\"Render/3D\"} 0' /tmp/metrics",
            "grep -qx 'node_textfile_scrape_error 0' /tmp/metrics",
        )

    with subtest("options reach intel_gpu_top"):
        machine.succeed("grep -qx -- '-J -s 5000 -d drm:/dev/dri/card0' ${dir}/fake-args")

    with subtest("sandbox"):
        machine.succeed("grep -qx no ${dir}/fake-escape")
        machine.fail("test -e /var/lib/escape")
        show = machine.succeed(
            "systemctl show intel-gpu-metrics -p User -p CapabilityBoundingSet -p ProtectSystem "
            "-p PrivateNetwork -p DevicePolicy -p NoNewPrivileges"
        )
        print(show)
        assert "ProtectSystem=strict" in show, show
        assert "PrivateNetwork=yes" in show, show
        assert "DevicePolicy=closed" in show, show
        assert "NoNewPrivileges=yes" in show, show
        caps = next(l for l in show.splitlines() if l.startswith("CapabilityBoundingSet="))
        assert sorted(caps.split("=", 1)[1].split()) == [
            "cap_dac_read_search",
            "cap_perfmon",
            "cap_sys_ptrace",
        ], caps

    with subtest("the pipeline ending restarts the unit"):
        before = machine.succeed("systemctl show -p NRestarts --value intel-gpu-metrics").strip()
        machine.succeed("touch /run/fake-gpu-exit")
        machine.wait_until_succeeds(
            f"[ \"$(systemctl show -p NRestarts --value intel-gpu-metrics)\" -gt {before} ]",
            timeout=90,
        )
        machine.succeed("rm /run/fake-gpu-exit")
        machine.wait_until_succeeds("test -s ${dir}/intel-gpu.prom", timeout=90)

    with subtest("stopping removes the file"):
        machine.succeed("systemctl stop intel-gpu-metrics")
        machine.fail("test -e ${dir}/intel-gpu.prom")
  '';
}
