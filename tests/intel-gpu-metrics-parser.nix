# The bridge script of modules/intel-gpu-metrics.nix against a recorded and
# a hand-written intel_gpu_top stream, no GPU needed: samples arriving in
# pieces, with and without commas between them, clients summed per program
# name, the prefix, promtool's check, and the exit on a malformed head. See
# tests/intel-gpu-metrics/parser-test.py.
{ pkgs }:
pkgs.runCommand "intel-gpu-metrics-parser"
  {
    nativeBuildInputs = [ pkgs.python3 ];
  }
  ''
    mkdir work
    python3 -I ${./intel-gpu-metrics/parser-test.py} \
      ${../modules/intel-gpu-metrics.py} ${./intel-gpu-metrics} "$PWD/work" \
      ${pkgs.prometheus.cli}/bin/promtool
    touch $out
  ''
