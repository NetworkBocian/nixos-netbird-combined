# Test of the render script without a VM (seconds).
# Checks: the owner password must be a bcrypt hash; secrets end up in the
# rendered configuration; trailing newlines are stripped; empty secrets and a
# store key that is not exactly base64 of 32 bytes (spaces, trailing garbage,
# missing padding) are refused, and so is an
# owner password hash with trailing spaces; special characters in secrets
# arrive unchanged (no injection).
# Run: nix-build tests -A render
# License: MIT
{
  pkgs ? import <nixpkgs> { },
}:

let
  inherit (pkgs) lib;

  sys = import (pkgs.path + "/nixos/lib/eval-config.nix") {
    inherit (pkgs.stdenv.hostPlatform) system;
    modules = [
      ../modules/combined.nix
      {
        boot.isContainer = true;
        system.stateVersion = "26.11";
        services.netbird.combined = {
          enable = true;
          domain = "netbird.example.org";
          settings.server.reverseProxy.trustedPeers = [ "10.0.0.1/32" ];
          settings.server.auth.owner.email = "admin@example.org";
          secretFiles = {
            "server.authSecret" = "/run/secrets/auth";
            "server.store.encryptionKey" = "/run/secrets/store";
            "server.auth.owner.password" = "/run/secrets/owner";
          };
        };
      }
    ];
  };

  # ExecStartPre = "<render-script> %d <target>"
  renderScript = builtins.head (
    lib.splitString " " sys.config.systemd.services.netbird-server.serviceConfig.ExecStartPre
  );
in
pkgs.runCommand "netbird-combined-render-test" { nativeBuildInputs = [ pkgs.jq ]; } ''
  # example hash from the bcrypt documentation (not a real password)
  hash='$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy'

  # base64 of 32 bytes "A" (test value, not a real key)
  key32='QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUE='

  setup() {
    mkdir -p "$1"
    printf 'relay-secret\n' > "$1/nb-server-authSecret"
    printf '%s\n' "$key32" > "$1/nb-server-store-encryptionKey"
    printf '%s\n' "$hash" > "$1/nb-server-auth-owner-password"
  }

  # must fail, message contains $2, no configuration written
  refused() {
    if ${renderScript} "$1" "$1.json" 2> "$1.err"; then
      echo "ERROR: $1 was accepted" >&2
      exit 1
    fi
    grep -qF "$2" "$1.err"
    test ! -e "$1.json"
    test ! -e "$1.json.tmp"
    echo "ok: $1 refused ($2)"
  }

  setup good
  ${renderScript} good good.json
  test "$(jq -r .server.auth.owner.password good.json)" = "$hash"
  test "$(jq -r .server.authSecret good.json)" = relay-secret
  test "$(jq -r .server.store.encryptionKey good.json)" = "$key32"
  test "$(jq -r .server.disableGeoliteUpdate good.json)" = true
  test "$(stat -c %a good.json)" = 600
  echo "ok: good accepted"

  setup bad; printf 'plaintext-password\n' > bad/nb-server-auth-owner-password
  refused bad 'must be a single bcrypt hash'

  setup empty; : > empty/nb-server-authSecret
  refused empty 'secret file for server.authSecret is empty'

  setup blank; printf '\n\n' > blank/nb-server-store-encryptionKey
  refused blank 'secret file for server.store.encryptionKey is empty'

  setup short; printf 'c3RvcmUta2V5\n' > short/nb-server-store-encryptionKey
  refused short 'exactly 32 bytes'

  # Windows line endings (CRLF): stripped like LF; store key still accepted
  setup crlf
  printf 'relay-secret\r\n' > crlf/nb-server-authSecret
  printf '%s\r\n' "$key32" > crlf/nb-server-store-encryptionKey
  printf '%s\r\n' "$hash" > crlf/nb-server-auth-owner-password
  ${renderScript} crlf crlf.json
  test "$(jq -r .server.authSecret crlf.json)" = relay-secret
  test "$(jq -r .server.store.encryptionKey crlf.json)" = "$key32"
  test "$(jq -r .server.auth.owner.password crlf.json)" = "$hash"
  echo "ok: crlf accepted, line endings stripped"

  # owner password with a trailing space: refused, it would reach Dex as is
  setup trailing; printf '%s \n' "$hash" > trailing/nb-server-auth-owner-password
  refused trailing 'must be a single bcrypt hash'

  # store key with a space inside: refused here, not only later by netbird-server
  setup keyspace; printf '%s %s\n' "''${key32:0:20}" "''${key32:20}" > keyspace/nb-server-store-encryptionKey
  refused keyspace 'without spaces'

  # store key that `base64 -d` would partly accept: trailing garbage (decodes
  # the first 32 bytes, then fails) and missing padding; base64.StdEncoding in
  # netbird-server rejects both
  setup keygarbage; printf '%s!!!!\n' "$key32" > keygarbage/nb-server-store-encryptionKey
  refused keygarbage 'exactly 32 bytes'
  setup keynopad; printf '%s\n' "''${key32%=}" > keynopad/nb-server-store-encryptionKey
  refused keynopad 'exactly 32 bytes'

  # owner password: a hash followed by more lines is refused
  setup twolines; printf '%s\nsecond-line\n' "$hash" > twolines/nb-server-auth-owner-password
  refused twolines 'must be a single bcrypt hash'

  # special characters: kept as they are, only trailing newlines stripped
  setup special
  printf '%s\nline2\n\n' 'q"b\\s$(id)`x`'"'"'}{"x":1}' > special/nb-server-authSecret
  ${renderScript} special special.json
  test "$(jq -r .server.authSecret special.json)" = "$(printf '%s\nline2' 'q"b\\s$(id)`x`'"'"'}{"x":1}')"
  test "$(jq '.server | has("x")' special.json)" = false
  echo "ok: special accepted, characters unchanged"

  echo "render-test: all checks passed" | tee $out
''
