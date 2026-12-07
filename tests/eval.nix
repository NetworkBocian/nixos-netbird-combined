# Evaluation checks without a VM: does the module reject misconfigurations?
# Run:      nix-instantiate --eval --strict --json -E 'import ./tests/eval.nix { }'
#           (or: nix-build tests -A eval)
# Expected: {"allPassed":true, …}
# License:  MIT
{
  pkgs ? import <nixpkgs> { },
}:

let
  inherit (pkgs) lib;

  evalWith =
    cfg:
    import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        ../modules/combined.nix
        {
          boot.isContainer = true;
          system.stateVersion = "26.11";
          services.netbird.combined = cfg;
        }
      ];
    };

  failedAssertions =
    cfg: map (a: a.message) (lib.filter (a: !a.assertion) (evalWith cfg).config.assertions);

  hasWarning = needle: cfg: lib.any (lib.hasInfix needle) (evalWith cfg).config.warnings;
  serviceOf = cfg: (evalWith cfg).config.systemd.services.netbird-server.serviceConfig;

  base = {
    enable = true;
    domain = "netbird.example.org";
    secretFiles = {
      "server.authSecret" = "/run/secrets/auth";
      "server.store.encryptionKey" = "/run/secrets/store";
    };
    settings.server.reverseProxy.trustedPeers = [ "10.0.0.1/32" ];
  };

  # true if exactly one assertion fails and its message contains `needle`
  failsWith =
    needle: cfg:
    let
      m = failedAssertions cfg;
    in
    lib.length m == 1 && lib.hasInfix needle (lib.head m);

  cases = {
    validConfig = failedAssertions base == [ ];
    noDomain = lib.length (failedAssertions (removeAttrs base [ "domain" ])) == 2;
    noStoreKey = failsWith "store.encryptionKey" (
      base // { secretFiles = { "server.authSecret" = "/run/secrets/auth"; }; }
    );
    noAuthSecret = failsWith "server.authSecret" (
      base // { secretFiles = { "server.store.encryptionKey" = "/run/secrets/store"; }; }
    );
    secretInSettings = failsWith "would end up in the Nix store" (
      lib.recursiveUpdate base { settings.server.authSecret = "not-secret"; }
    );
    dsnWithPassword = failsWith "server.store.dsn" (
      lib.recursiveUpdate base {
        settings.server.store = {
          engine = "postgres";
          dsn = "postgres://nb:secret@db/nb";
        };
      }
    );
    cidrWithoutMask = failsWith "must be CIDRs" (
      lib.recursiveUpdate base { settings.server.reverseProxy.trustedPeers = [ "10.0.0.1" ]; }
    );
    # default: no online GeoLite check at start (0.82 would not start without internet)
    geoliteOfflineByDefault = (evalWith base).config.services.netbird.combined.settings.server.disableGeoliteUpdate;
    geoliteCanBeDisabled =
      !(evalWith (lib.recursiveUpdate base { settings.server.disableGeoliteUpdate = false; }))
        .config.services.netbird.combined.settings.server.disableGeoliteUpdate;
    # owner password via secretFiles is allowed (the bcrypt check runs at start)
    ownerPasswordAsSecretFile =
      failedAssertions (
        lib.recursiveUpdate base {
          secretFiles."server.auth.owner.password" = "/run/secrets/owner";
          settings.server.auth.owner.email = "admin@example.org";
        }
      ) == [ ];
    ownerPasswordInSettings = failsWith "server.auth.owner.password" (
      lib.recursiveUpdate base { settings.server.auth.owner.password = "secret"; }
    );
    listenWithoutPort = failsWith "must end in" (
      lib.recursiveUpdate base { settings.server.listenAddress = "0.0.0.0"; }
    );

    # security review (2026-12-06)
    secretInEnvironment = failsWith "Use `environmentFile`" (
      base // { environment.NB_AUTH_SECRET = "not-secret"; }
    );
    dsnWithPasswordInEnvironment = failsWith "NB_STORE_ENGINE_POSTGRES_DSN" (
      base // { environment.NB_STORE_ENGINE_POSTGRES_DSN = "host=db user=nb password=secret"; }
    );
    environmentWithoutSecret = failedAssertions (base // { environment.NB_DISABLE_GEOLOCATION = "true"; }) == [ ];
    invalidSecretPath = failsWith "dot-separated" (
      lib.recursiveUpdate base { secretFiles."server.auth'x" = "/run/secrets/x"; }
    );
    unknownSecretPathWarns = hasWarning "not known secret fields" (
      lib.recursiveUpdate base { secretFiles."server.authsecret" = "/run/secrets/x"; }
    );
    knownSecretPathNoWarning = !(hasWarning "not known secret fields" (
      lib.recursiveUpdate base { secretFiles."server.auth.sessionCookieEncryptionKey" = "/run/secrets/c"; }
    ));
    stunsWithPasswordWarns = hasWarning "stuns contains passwords" (
      lib.recursiveUpdate base {
        settings.server.stuns = [ { uri = "turn:turn.example.org:3478"; username = "u"; password = "p"; } ];
      }
    );
    privateUsersByDefault = serviceOf base ? PrivateUsers && (serviceOf base).PrivateUsers;
    noPrivateUsersOnPort443 =
      let
        s = serviceOf (lib.recursiveUpdate base { settings.server.listenAddress = ":443"; });
      in
      !s.PrivateUsers && s.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ];
  };
in
cases // { allPassed = lib.all (x: x) (lib.attrValues cases); }
