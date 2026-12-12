# Tests for the services.netbird.combined module.
# Without flakes, run from the repository root:
#   nix-build tests             # all checks
#   nix-build tests -A eval     # evaluation checks (seconds)
#   nix-build tests -A render   # render script (seconds, no VM)
#   nix-build tests -A caddy    # generated Caddy configurations (caddy adapt, no VM)
#   nix-build tests -A vm       # VM test (server + two clients, needs KVM)
#   nix-build tests -A vm-proxy     # VM test: Caddy on a proxy host, firewall, headers
#   nix-build tests -A vm-postgres  # VM test: local PostgreSQL
#   nix-build tests -A vm-guide     # VM test: docs/getting-started.md, local setup
#   bash tests/run.sh           # all of them with a summary (needs flakes)
#   nix-instantiate --eval --strict --json -E 'import ./tests/eval.nix { }'   # as JSON
# nixpkgs comes from <nixpkgs>; use -I nixpkgs=<path or tarball> for another version.
# With flakes: nix flake check (see flake.nix).
# License: MIT
{
  pkgs ? import <nixpkgs> { },
}:

let
  inherit (pkgs) lib;
  results = import ./eval.nix { inherit pkgs; };
  failed = lib.attrNames (lib.filterAttrs (n: v: n != "allPassed" && v != true) results);

  evalExample =
    example:
    import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        ../modules/combined.nix
        example
        {
          boot.isContainer = true;
          system.stateVersion = "26.11";
        }
      ];
    };

  vmTest =
    file:
    pkgs.testers.runNixOSTest {
      imports = [ file ];
      # In nixpkgs the module would be listed in module-list.nix; here it is imported directly.
      defaults.imports = [ ../modules/combined.nix ];
    };
in
{
  # fails at evaluation time and names the failed cases
  eval =
    assert lib.assertMsg (
      failed == [ ]
    ) "netbird-combined evaluation checks failed: ${toString failed}";
    pkgs.runCommand "netbird-combined-eval" { } ''
      echo "eval: ${toString (lib.length (lib.attrNames results) - 1)} cases passed" | tee $out
    '';

  render = import ./render.nix { inherit pkgs; };

  # Caddy accepts the generated configurations of both examples, and the
  # /api/setup block comes before the gRPC route
  caddy =
    pkgs.runCommand "netbird-combined-caddy"
      {
        nativeBuildInputs = [ pkgs.caddy ];
        local = (evalExample ../examples/caddy.nix).config.services.caddy.configFile;
        remote = (evalExample ../examples/proxy-host.nix).config.services.caddy.configFile;
      }
      ''
        for f in "$local" "$remote"; do
          caddy adapt --config "$f" --adapter caddyfile > adapted.json
          setup=$(grep -ob '"/api/setup"' adapted.json | head -n1 | cut -d: -f1)
          grpc=$(grep -ob 'application/grpc' adapted.json | head -n1 | cut -d: -f1)
          [ -n "$setup" ] && [ -n "$grpc" ] && [ "$setup" -lt "$grpc" ] \
            || { echo "route order wrong in $f"; exit 1; }
        done
        grep -q '10.0.0.3:8080' adapted.json
        echo "caddy: both configurations adapted, /api/setup before gRPC" | tee $out
      '';

  vm = vmTest ./netbird-combined.nix;
  vm-proxy = vmTest ./proxy.nix;
  vm-postgres = vmTest ./postgres.nix;
  vm-guide = vmTest ./guide.nix;
}
