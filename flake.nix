{
  description = "Intel GPU (i915) load as Prometheus metrics on NixOS: intel_gpu_top into node_exporter's textfile collector, sandboxed";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;
      forSystems = systems: f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      nixosModules = {
        intel-gpu-metrics = ./modules/intel-gpu-metrics.nix;
        default = ./modules/intel-gpu-metrics.nix;
      };

      checks =
        forSystems [ "x86_64-linux" "aarch64-darwin" ] (pkgs: {
          # The bridge script against recorded and hand-written streams.
          intel-gpu-metrics-parser = import ./tests/intel-gpu-metrics-parser.nix { inherit pkgs; };
        })
        // {
          x86_64-linux =
            let
              pkgs = nixpkgs.legacyPackages.x86_64-linux;
            in
            {
              intel-gpu-metrics-parser = import ./tests/intel-gpu-metrics-parser.nix { inherit pkgs; };
              # NixOS VM test with a stand-in intel_gpu_top, no GPU needed.
              intel-gpu-metrics = import ./tests/intel-gpu-metrics.nix { inherit pkgs; };
            };
        };

      formatter = forSystems [ "x86_64-linux" "aarch64-darwin" ] (pkgs: pkgs.nixfmt-tree);
    };
}
