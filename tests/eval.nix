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

  # true if evaluating the service fails (for example a type error)
  rejects = cfg: !(builtins.tryEval (builtins.deepSeq (serviceOf cfg).LoadCredential true)).success;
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

  # base configuration without any reverseProxy settings (module defaults)
  baseDefaults = removeAttrs base [ "settings" ];

  # the complete example from examples/caddy.nix
  example = import (pkgs.path + "/nixos/lib/eval-config.nix") {
    inherit (pkgs.stdenv.hostPlatform) system;
    modules = [
      ../modules/combined.nix
      ../examples/caddy.nix
      {
        boot.isContainer = true;
        system.stateVersion = "26.11";
      }
    ];
  };
  exampleCaddy = example.config.services.caddy.virtualHosts."netbird.example.com".extraConfig;

  # examples/proxy-host.nix: Caddy part only, server on another host
  proxyExample = import (pkgs.path + "/nixos/lib/eval-config.nix") {
    inherit (pkgs.stdenv.hostPlatform) system;
    modules = [
      ../modules/combined.nix
      ../examples/proxy-host.nix
      {
        boot.isContainer = true;
        system.stateVersion = "26.11";
      }
    ];
  };

  # full system configuration for a module configuration (options outside
  # services.netbird.combined, e.g. the firewall backend)
  evalSystem =
    extra: cfg:
    import (pkgs.path + "/nixos/lib/eval-config.nix") {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        ../modules/combined.nix
        extra
        {
          boot.isContainer = true;
          system.stateVersion = "26.11";
          services.netbird.combined = cfg;
        }
      ];
    };
  caddyOf = cfg: (evalWith cfg).config.services.caddy.virtualHosts."netbird.example.org".extraConfig;
  withProxy = lib.recursiveUpdate baseDefaults {
    proxyAddresses = [
      "10.0.0.2/32"
      "fd00::2/128"
    ];
  };
  withDb = baseDefaults // {
    database.createLocally = true;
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
      base
      // {
        secretFiles = {
          "server.authSecret" = "/run/secrets/auth";
        };
      }
    );
    noAuthSecret = failsWith "server.authSecret" (
      base
      // {
        secretFiles = {
          "server.store.encryptionKey" = "/run/secrets/store";
        };
      }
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
    dsnWithSpacedPassword = failsWith "server.store.dsn" (
      lib.recursiveUpdate base {
        settings.server.store = {
          engine = "postgres";
          dsn = "host=db user=nb password = secret dbname=nb";
        };
      }
    );
    # a database named like the keyword is not a password
    dsnWithoutPasswordAllowed =
      failedAssertions (
        lib.recursiveUpdate base {
          settings.server.store = {
            engine = "postgres";
            dsn = "host=/run/postgresql user=nb dbname=nopassword sslmode=disable";
          };
        }
      ) == [ ];
    cidrWithoutMask = failsWith "must be CIDRs" (
      lib.recursiveUpdate base { settings.server.reverseProxy.trustedPeers = [ "10.0.0.1" ]; }
    );
    # entries netip.ParsePrefix rejects (netbird-server would drop them silently)
    cidrInvalidEntries =
      lib.all
        (
          e:
          failsWith "must be CIDRs" (
            lib.recursiveUpdate base { settings.server.reverseProxy.trustedPeers = [ e ]; }
          )
        )
        [
          "10.0.0.1/99"
          "999.1.1.1/24"
          "10.0.0.01/32"
          "10.0.0.0/08"
          ":::/64"
          "::/129"
          "gggg::/64"
          "abc/12"
        ];
    cidrValidEntries =
      failedAssertions (
        lib.recursiveUpdate base {
          settings.server.reverseProxy.trustedPeers = [
            "10.0.0.2/32"
            "0.0.0.0/0"
            "192.168.1.0/24"
            "::1/128"
            "fd00::/8"
            "2001:db8::1/64"
          ];
        }
      ) == [ ];
    proxyAddressesInvalid = failsWith "proxyAddresses must be CIDRs" (
      base // { proxyAddresses = [ "10.0.0.2/33" ]; }
    );
    # default: no online GeoLite check at start (0.82 would not start without internet)
    geoliteOfflineByDefault =
      (evalWith base).config.services.netbird.combined.settings.server.disableGeoliteUpdate;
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
    listenPortZero = failsWith "from 1 to 65535" (
      lib.recursiveUpdate base { settings.server.listenAddress = ":0"; }
    );
    listenPortTooHigh = failsWith "from 1 to 65535" (
      lib.recursiveUpdate base { settings.server.listenAddress = ":65536"; }
    );
    # the store key is required in secretFiles even when environmentFile is set
    storeKeyNotFromEnvironment = failsWith "only check a key from secretFiles" (
      base
      // {
        environmentFile = "/run/secrets/netbird.env";
        secretFiles = {
          "server.authSecret" = "/run/secrets/auth";
        };
      }
    );

    # security review (2026-12-06)
    secretInEnvironment = failsWith "Use `environmentFile`" (
      base // { environment.NB_AUTH_SECRET = "not-secret"; }
    );
    dsnWithPasswordInEnvironment = failsWith "NB_STORE_ENGINE_POSTGRES_DSN" (
      base // { environment.NB_STORE_ENGINE_POSTGRES_DSN = "host=db user=nb password=secret"; }
    );
    environmentWithoutSecret =
      failedAssertions (base // { environment.NB_DISABLE_GEOLOCATION = "true"; }) == [ ];
    invalidSecretPath = failsWith "dot-separated" (
      lib.recursiveUpdate base { secretFiles."server.auth'x" = "/run/secrets/x"; }
    );
    unknownSecretPathWarns = hasWarning "not known secret fields" (
      lib.recursiveUpdate base { secretFiles."server.authsecret" = "/run/secrets/x"; }
    );
    knownSecretPathNoWarning =
      !(hasWarning "not known secret fields" (
        lib.recursiveUpdate base {
          secretFiles."server.auth.sessionCookieEncryptionKey" = "/run/secrets/c";
        }
      ));
    stunsWithPasswordWarns = hasWarning "stuns contains passwords" (
      lib.recursiveUpdate base {
        settings.server.stuns = [
          {
            uri = "turn:turn.example.org:3478";
            username = "u";
            password = "p";
          }
        ];
      }
    );
    # secretFiles and environmentFile only accept absolute paths outside the
    # Nix store (types.externalPath); evaluation must fail for a store path
    storePathInSecretFilesRejected = rejects (
      lib.recursiveUpdate base {
        secretFiles."server.authSecret" = "/nix/store/1jvhxmfx4cp56q7y7p40i5lmljc9yawz-secret";
      }
    );
    storePathInEnvironmentFileRejected = rejects (
      base // { environmentFile = "/nix/store/1jvhxmfx4cp56q7y7p40i5lmljc9yawz-env"; }
    );
    # reverse proxy: only localhost is trusted by default, no warning;
    # an explicitly empty list warns (netbird-server would trust everyone)
    trustedPeersLocalhostByDefault =
      (evalWith baseDefaults).config.services.netbird.combined.settings.server.reverseProxy.trustedPeers
      == [
        "127.0.0.1/32"
        "::1/128"
      ];
    noProxyWarningByDefault = !(hasWarning "trustedPeers is empty" baseDefaults);
    emptyTrustedPeersWarns = hasWarning "trustedPeers is empty" (
      lib.recursiveUpdate base { settings.server.reverseProxy.trustedPeers = [ ]; }
    );
    # examples/caddy.nix evaluates to a complete system without failed assertions
    # or warnings, blocks the owner setup and keeps port 8080 closed
    exampleEvaluates =
      lib.filter (a: !a.assertion) example.config.assertions == [ ]
      && example.config.warnings == [ ]
      && lib.isString example.config.system.build.toplevel.drvPath;
    exampleBlocksSetup = lib.hasInfix "handle /api/setup {" exampleCaddy;
    exampleKeeps8080Closed = !(lib.elem 8080 example.config.networking.firewall.allowedTCPPorts);
    exampleUsesCaddyOption = example.config.services.netbird.combined.caddy.enable;
    proxyExampleEvaluates =
      lib.filter (a: !a.assertion) proxyExample.config.assertions == [ ]
      && proxyExample.config.warnings == [ ]
      && !proxyExample.config.systemd.services ? netbird-server
      &&
        lib.hasInfix "reverse_proxy h2c://10.0.0.3:8080"
          proxyExample.config.services.caddy.virtualHosts."netbird.example.com".extraConfig;

    # setupPat (2026-12-07)
    setupPatOffByDefault =
      !((evalWith base).config.systemd.services.netbird-server.environment ? NB_SETUP_PAT_ENABLED);
    setupPatSetsEnvironment =
      (evalWith (base // { setupPat = true; }))
      .config.systemd.services.netbird-server.environment.NB_SETUP_PAT_ENABLED == "true";

    # proxyAddresses: 8080 only for the proxy, trusted by default
    proxyAddressesTrusted =
      (evalWith withProxy).config.services.netbird.combined.settings.server.reverseProxy.trustedPeers == [
        "10.0.0.2/32"
        "fd00::2/128"
      ];
    proxyAddressesIptables =
      let
        c = (evalWith withProxy).config.networking.firewall.extraCommands;
      in
      lib.hasInfix "iptables -A nixos-fw -p tcp -s 10.0.0.2/32 --dport 8080 -j nixos-fw-accept" c
      && lib.hasInfix "ip6tables -A nixos-fw -p tcp -s fd00::2/128 --dport 8080 -j nixos-fw-accept" c;
    proxyAddressesNftables =
      let
        c =
          (evalSystem { networking.nftables.enable = true; } withProxy)
          .config.networking.firewall.extraInputRules;
      in
      lib.hasInfix "ip saddr { 10.0.0.2/32 } tcp dport 8080 accept" c
      && lib.hasInfix "ip6 saddr { fd00::2/128 } tcp dport 8080 accept" c;
    openFirewallWithProxyKeeps8080Closed =
      let
        fw = (evalWith (withProxy // { openFirewall = true; })).config.networking.firewall;
      in
      !(lib.elem 8080 fw.allowedTCPPorts) && lib.elem 3478 fw.allowedUDPPorts;
    # Caddy on the same host: openFirewall opens 80/443, never 8080
    openFirewallWithCaddyKeeps8080Closed =
      let
        fw =
          (evalWith (
            base
            // {
              openFirewall = true;
              caddy.enable = true;
            }
          )).config.networking.firewall;
      in
      !(lib.elem 8080 fw.allowedTCPPorts)
      && lib.elem 443 fw.allowedTCPPorts
      && lib.elem 80 fw.allowedTCPPorts
      && lib.elem 3478 fw.allowedUDPPorts;
    # proxy host without the server (examples/proxy-host.nix): openFirewall
    # opens 80/443 there, no STUN and no 8080
    openFirewallOnProxyHost =
      let
        fw = proxyExample.config.networking.firewall;
      in
      lib.elem 80 fw.allowedTCPPorts
      && lib.elem 443 fw.allowedTCPPorts
      && !(lib.elem 8080 fw.allowedTCPPorts)
      && fw.allowedUDPPorts == [ ];
    openFirewallWithoutProxyWarns = hasWarning "bypassing any reverse proxy" (
      base // { openFirewall = true; }
    );
    openFirewallWithCaddyQuiet =
      !(hasWarning "bypassing any reverse proxy" (
        base
        // {
          openFirewall = true;
          caddy.enable = true;
        }
      ));
    openFirewallWithProxyAddressesQuiet =
      !(hasWarning "bypassing any reverse proxy" (withProxy // { openFirewall = true; }));
    openFirewallWithoutProxyOpens8080 =
      lib.elem 8080
        (evalWith (base // { openFirewall = true; })).config.networking.firewall.allowedTCPPorts;
    proxyAddressWithoutMask = failsWith "proxyAddresses must be CIDRs" (
      base // { proxyAddresses = [ "10.0.0.2" ]; }
    );

    # local PostgreSQL
    createLocallyUsesPostgres =
      let
        srv = (evalWith withDb).config.services.netbird.combined.settings.server;
      in
      srv.store.engine == "postgres"
      && srv.activityStore.engine == "postgres"
      && srv.authStore.engine == "postgres"
      && srv.store.dsn == "host=/run/postgresql user=netbird-server dbname=netbird-server sslmode=disable"
      &&
        srv.authStore.dsn
        == "host=/run/postgresql user=netbird-server dbname=netbird-server-auth sslmode=disable";
    createLocallyStaticUser =
      let
        s = serviceOf withDb;
      in
      !s.DynamicUser && s.User == "netbird-server" && s.Group == "netbird-server";
    createLocallyDatabases =
      let
        c = (evalWith withDb).config;
      in
      c.services.postgresql.enable
      &&
        c.services.postgresql.ensureDatabases == [
          "netbird-server"
          "netbird-server-events"
          "netbird-server-auth"
        ]
      && lib.elem "postgresql-setup.service" c.systemd.services.netbird-server.requires
      && lib.hasInfix ''ALTER DATABASE "netbird-server-auth" OWNER TO "netbird-server"'' c.systemd.services.postgresql-setup.postStart;
    # database names go into SQL and DSNs: plain identifiers only
    dbNameWithQuoteRejected =
      !(builtins.tryEval (
        builtins.deepSeq
          (evalWith (lib.recursiveUpdate withDb { database.names.auth = "x\" OWNER TO postgres; --"; }))
          .config.services.postgresql.ensureDatabases
          true
      )).success;
    dbNameWithSpaceRejected =
      !(builtins.tryEval (
        builtins.deepSeq
          (evalWith (lib.recursiveUpdate withDb { database.names.store = "netbird password=x"; }))
          .config.services.netbird.combined.settings.server.store.dsn
          true
      )).success;
    dbNameCustomAccepted =
      lib.elem "nb_events"
        (evalWith (lib.recursiveUpdate withDb { database.names.activity = "nb_events"; }))
        .config.services.postgresql.ensureDatabases;
    createLocallyNoAssertions = failedAssertions withDb == [ ];
    createLocallyWithSqliteFails = failsWith "createLocally needs" (
      lib.recursiveUpdate withDb { settings.server.store.engine = "sqlite"; }
    );
    dynamicUserWithoutDatabase = (serviceOf base).DynamicUser;

    # proxyAddresses/openFirewall without the NixOS firewall protect nothing
    firewallDisabledWarns =
      let
        c = (evalSystem { networking.firewall.enable = false; } withProxy).config;
      in
      lib.any (lib.hasInfix "which is disabled (networking.firewall.enable = false)") c.warnings;
    firewallDisabledWithoutFirewallOptionsQuiet =
      let
        c = (evalSystem { networking.firewall.enable = false; } base).config;
      in
      !(lib.any (lib.hasInfix "which is disabled (networking.firewall.enable = false)") c.warnings);
    noFirewallWarningByDefault = !(hasWarning "which is disabled" withProxy);

    defaultRouteWarns = hasWarning "trusts X-Forwarded-For from every client" (
      lib.recursiveUpdate base { settings.server.reverseProxy.trustedPeers = [ "0.0.0.0/0" ]; }
    );
    defaultRouteInProxyAddressesWarns = hasWarning "trusts X-Forwarded-For from every client" (
      base // { proxyAddresses = [ "::/0" ]; }
    );
    noDefaultRouteWarningByDefault = !(hasWarning "trusts X-Forwarded-For from every client" base);

    # privacy by default: no usage statistics unless enabled
    anonymousMetricsOffByDefault =
      (evalWith base).config.services.netbird.combined.settings.server.disableAnonymousMetrics;
    anonymousMetricsCanBeEnabled =
      !(evalWith (lib.recursiveUpdate base { settings.server.disableAnonymousMetrics = false; }))
      .config.services.netbird.combined.settings.server.disableAnonymousMetrics;

    # admin command
    adminCommandByDefault =
      lib.any (p: (p.name or "") == "netbird-server-admin")
        (evalWith base).config.environment.systemPackages;
    adminCommandCanBeDisabled =
      !(lib.any (p: (p.name or "") == "netbird-server-admin")
        (evalWith (base // { adminCommand = false; })).config.environment.systemPackages
      );

    # Caddy part
    caddyRoutes =
      let
        c = caddyOf (base // { caddy.enable = true; });
      in
      lib.hasInfix "handle /api/setup {" c
      && lib.hasInfix "reverse_proxy h2c://127.0.0.1:8080" c
      && lib.hasInfix "@netbird_backend path /relay* /ws-proxy/* /api/* /oauth2/*" c
      && lib.hasInfix "file_server" c
      && lib.hasInfix "Strict-Transport-Security" c;
    caddyFollowsListenPort = lib.hasInfix "reverse_proxy 127.0.0.1:9443" (
      caddyOf (
        lib.recursiveUpdate base {
          caddy.enable = true;
          settings.server.listenAddress = ":9443";
        }
      )
    );
    caddyOptionalParts =
      let
        c = caddyOf (
          base
          // {
            caddy = {
              enable = true;
              dashboard = false;
              blockSetup = false;
              securityHeaders = false;
            };
          }
        );
      in
      !(lib.hasInfix "/api/setup" c)
      && !(lib.hasInfix "file_server" c)
      && !(lib.hasInfix "Strict-Transport-Security" c)
      && lib.hasInfix "respond 404" c;
    caddyDashboardSettings =
      let
        d = (evalWith (base // { caddy.enable = true; })).config.services.netbird.server.dashboard;
      in
      d.enable
      && !d.enableNginx
      && d.settings.AUTH_CLIENT_ID == "netbird-dashboard"
      && d.settings.AUTH_AUTHORITY == "https://netbird.example.org/oauth2";
    caddyWithoutServerNeedsBackend = failsWith "set `caddy.backend`" {
      domain = "netbird.example.org";
      caddy.enable = true;
    };
    caddyOffByDefault = !(evalWith base).config.services.caddy.enable;

    privateUsersByDefault = serviceOf base ? PrivateUsers && (serviceOf base).PrivateUsers;
    noPrivateUsersOnPort443 =
      let
        s = serviceOf (lib.recursiveUpdate base { settings.server.listenAddress = ":443"; });
      in
      !s.PrivateUsers && s.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ];
  };
in
cases // { allPassed = lib.all (x: x) (lib.attrValues cases); }
