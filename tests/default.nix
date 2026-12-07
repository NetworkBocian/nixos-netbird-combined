# Tests for the services.netbird.combined module.
# Without flakes, run from the repository root:
#   nix-build tests             # all checks
#   nix-build tests -A eval     # evaluation checks (seconds)
#   nix-build tests -A render   # render script (seconds, no VM)
#   nix-build tests -A vm       # VM test (server + two clients, needs KVM)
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
in
{
  # fails at evaluation time and names the failed cases
  eval =
    assert lib.assertMsg (failed == [ ]) "netbird-combined evaluation checks failed: ${toString failed}";
    pkgs.runCommand "netbird-combined-eval" { } ''
      echo "eval: ${toString (lib.length (lib.attrNames results) - 1)} cases passed" | tee $out
    '';

  render = import ./render.nix { inherit pkgs; };

  vm = pkgs.testers.runNixOSTest {
    imports = [ ./netbird-combined.nix ];
    # In nixpkgs the module would be listed in module-list.nix; here it is imported directly.
    defaults.imports = [ ../modules/combined.nix ];
  };
}
