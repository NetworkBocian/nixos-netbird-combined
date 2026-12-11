# Parts adapted from tioan/nixos-netbird-server
# (https://github.com/tioan/nixos-netbird-server), Copyright (c) 2026 tioan, MIT License.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.netbird.combined;
  inherit (lib) mkOption types;

  json = pkgs.formats.json { };

  stateDir = "/var/lib/netbird-server";
  runtimeDir = "/run/netbird-server";
  # JSON is valid YAML; netbird-server parses the file with yaml.v3.
  runtimeConfig = "${runtimeDir}/config.yaml";

  srv = cfg.settings.server;

  # Port of listenAddress (":8080" / "0.0.0.0:8080"). netbird-server binds the
  # port on all addresses, so only the port matters.
  listenPortMatch = builtins.match ".*:([0-9]+)$" srv.listenAddress;
  listenPort = if listenPortMatch == null then null else lib.toInt (builtins.head listenPortMatch);
  needsPrivPort = listenPort != null && listenPort < 1024;

  # Secrets: configuration path ("server.authSecret") -> credential name
  secretList = lib.imap0 (i: path: {
    inherit path;
    var = "s${toString i}";
    name = "nb-" + lib.replaceStrings [ "." ] [ "-" ] path;
    file = cfg.secretFiles.${path};
    jqPath = builtins.toJSON (lib.splitString "." path);
  }) (lib.attrNames cfg.secretFiles);

  hasSecret = path: cfg.secretFiles ? ${path};

  # secretFiles keys: dot-separated identifiers only. Other characters
  # (', ", :, /) would break the quoting in the render script or LoadCredential=.
  validSecretPath = p: builtins.match "[A-Za-z][A-Za-z0-9_]*([.][A-Za-z][A-Za-z0-9_]*)*" p != null;
  badSecretPaths = lib.filter (p: !(validSecretPath p)) (lib.attrNames cfg.secretFiles);

  # Known secret fields (netbird-server 0.82/0.83). netbird-server silently
  # ignores unknown fields, so a typo would otherwise go unnoticed.
  knownSecretPaths = [
    "server.authSecret"
    "server.store.encryptionKey"
    "server.auth.sessionCookieEncryptionKey"
    "server.auth.owner.password"
    "server.relays.secret"
  ]
  ++ map (s: "server.${s}.dsn") storeSections;
  unknownSecretPaths = lib.filter (p: validSecretPath p && !(lib.elem p knownSecretPaths)) (
    lib.attrNames cfg.secretFiles
  );

  # The owner password is passed to Dex unchanged (StaticPasswords[].Hash) and
  # must be a bcrypt hash; plaintext would only fail at login. The content is not
  # known at evaluation time, so it is checked before every start.
  ownerPasswordSecret = lib.findFirst (s: s.path == "server.auth.owner.password") null secretList;
  storeKeySecret = lib.findFirst (s: s.path == "server.store.encryptionKey") null secretList;

  settingsFile = json.generate "netbird-server-settings.json" cfg.settings;

  # render <credentials-dir> <target>: settings + secrets -> final configuration.
  # Trailing line endings (LF or CRLF) of the secret files are stripped.
  renderScript = pkgs.writeShellScript "netbird-server-render-config" ''
    set -euo pipefail
    umask 077
    fail() {
      echo "netbird-server: $*" >&2
      exit 1
    }
    # Refuse empty secret files: without store.encryptionKey netbird-server
    # silently generates a new key and previously encrypted data becomes
    # unreadable (fail closed instead of fail open).
    ${lib.concatMapStrings (s: ''
      ${lib.getExe pkgs.gnugrep} -q '[^[:space:]]' "$1/${s.name}" \
        || fail "secret file for ${s.path} is empty"
    '') secretList}
    # value exactly as it is rendered below: trailing line endings (LF, CRLF)
    # removed, nothing else, so the checks see what netbird-server will see
    value() {
      ${lib.getExe pkgs.jq} -Rrs 'sub("[\r\n]+$"; "")' "$1"
    }
    ${lib.optionalString (storeKeySecret != null) ''
      # Store key: standard base64 of exactly 32 bytes (AES-256,
      # util/crypt/crypt.go decodes it with base64.StdEncoding). That is
      # exactly 43 characters of the base64 alphabet and one "=", nothing else:
      # stricter than `base64 -d`, which accepts missing padding and decodes
      # the start of a value with trailing garbage.
      key=$(value "$1/${storeKeySecret.name}")
      if ! [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
        fail "server.store.encryptionKey must be base64 of exactly 32 bytes, without spaces (openssl rand -base64 32)"
      fi
    ''}
    ${lib.optionalString (ownerPasswordSecret != null) ''
      # a single bcrypt hash, nothing before or after it (no further lines,
      # no trailing spaces)
      pw=$(value "$1/${ownerPasswordSecret.name}")
      bcrypt='^\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}$'
      if ! [[ "$pw" =~ $bcrypt ]]; then
        fail "server.auth.owner.password must be a single bcrypt hash (htpasswd -nBC 12 \"\" | cut -d: -f2 asks for the password), not plaintext"
      fi
    ''}
    ${lib.getExe pkgs.jq} \
      ${lib.concatMapStringsSep " " (s: ''--rawfile ${s.var} "$1/${s.name}"'') secretList} \
      '.${
        lib.concatMapStrings (
          s: " | setpath(${s.jqPath}; \$${s.var} | sub(\"[\\r\\n]+$\"; \"\"))"
        ) secretList
      }' ${settingsFile} > "$2.tmp"
    # absolute path: netbird-server-admin runs this without the PATH of a NixOS service
    ${pkgs.coreutils}/bin/mv "$2.tmp" "$2"
  '';

  # Fields that must never be set in `settings` (they would end up in the store)
  forbiddenInSettings = [
    [ "authSecret" ]
    [
      "store"
      "encryptionKey"
    ]
    [
      "auth"
      "sessionCookieEncryptionKey"
    ]
    [
      "auth"
      "owner"
      "password"
    ]
    [
      "relays"
      "secret"
    ]
  ];
  # A DSN is only rejected if it contains a password (socket/peer auth is fine)
  # (key/value form also with spaces around "=", which libpq and pgx accept)
  dsnHasPassword =
    d:
    builtins.match "(.*[[:space:]])?password[[:space:]]*=.*" d != null
    || lib.hasInfix "password=" d
    || builtins.match ".*://[^/@]*:[^/@]*@.*" d != null;
  storeSections = [
    "store"
    "activityStore"
    "accessLogStore"
    "authStore"
  ];
  leakedSecrets =
    lib.filter (p: lib.hasAttrByPath p srv) forbiddenInSettings
    ++ lib.concatMap (
      s:
      lib.optional (dsnHasPassword (srv.${s}.dsn or "")) [
        s
        "dsn"
      ]
    ) storeSections;

  # External STUN/TURN servers with a password: lists cannot be set through
  # secretFiles, so the password would be in the Nix store (warning only).
  stunsWithPassword = lib.filter (h: (h.password or "") != "") (srv.stuns or [ ]);

  # Secrets in `environment` end up in the unit file in the Nix store.
  # Names from the sources of 0.82 (NB_IDP_SESSION_COOKIE_ENCRYPTION_KEY,
  # *_POSTGRES_DSN) and 0.83 (NB_AUTH_SECRET, NB_STORE_ENCRYPTION_KEY).
  leakedEnv = lib.filter (
    n:
    builtins.match "NB_.*(SECRET|ENCRYPTION_KEY|PASSWORD|TOKEN).*" n != null
    || (lib.hasSuffix "_DSN" n && dsnHasPassword cfg.environment.${n})
  ) (lib.attrNames cfg.environment);

  # netbird-server parses these with netip.ParsePrefix and silently drops
  # invalid entries; if none is left, trustedPeers is empty and it trusts
  # X-Forwarded-For from every client. So check them strictly here:
  # IPv4 with octets <= 255 and a prefix <= 32, no leading zeros (rejected by
  # netip); IPv6 through lib.network (RFC 4291 forms, prefix <= 128). An
  # explicit prefix length is required in both cases.
  ipv4Cidr = builtins.match "(0|[1-9][0-9]{0,2})[.](0|[1-9][0-9]{0,2})[.](0|[1-9][0-9]{0,2})[.](0|[1-9][0-9]{0,2})/(0|[1-9][0-9]?)";
  isIpv6Cidr =
    s:
    lib.hasInfix ":" s
    && builtins.match ".*/(0|[1-9][0-9]{0,2})" s != null
    && (builtins.tryEval (
      let
        a = lib.network.ipv6.fromString s;
      in
      builtins.deepSeq a true
    )).success;
  isCidr =
    s:
    let
      m4 = ipv4Cidr s;
    in
    if m4 != null then
      lib.all (x: lib.toInt x <= 255) (lib.init m4) && lib.toInt (lib.last m4) <= 32
    else
      isIpv6Cidr s;
  rp = srv.reverseProxy or { };
  proxyEntries = (rp.trustedHTTPProxies or [ ]) ++ (rp.trustedPeers or [ ]);
  badCidrs = lib.filter (s: !(isCidr s)) proxyEntries;
  # a /0 entry trusts X-Forwarded-For from everyone (address spoofing)
  defaultRoutes = lib.filter (s: lib.hasSuffix "/0" s) (proxyEntries ++ cfg.proxyAddresses);

  hasExternalRelay = (srv.relays.addresses or [ ]) != [ ];

  # Firewall restricted to the reverse proxy (proxyAddresses)
  proxyV4 = lib.filter (a: !(lib.hasInfix ":" a)) cfg.proxyAddresses;
  proxyV6 = lib.filter (lib.hasInfix ":") cfg.proxyAddresses;
  badProxyAddresses = lib.filter (s: !(isCidr s)) cfg.proxyAddresses;
  proxyPort = toString listenPort;
  proxyIptables = lib.concatStrings (
    map (a: ''
      iptables -A nixos-fw -p tcp -s ${a} --dport ${proxyPort} -j nixos-fw-accept
    '') proxyV4
    ++ map (a: ''
      ip6tables -A nixos-fw -p tcp -s ${a} --dport ${proxyPort} -j nixos-fw-accept
    '') proxyV6
  );
  proxyNftables = lib.concatStrings (
    lib.optional (proxyV4 != [ ]) ''
      ip saddr { ${lib.concatStringsSep ", " proxyV4} } tcp dport ${proxyPort} accept
    ''
    ++ lib.optional (proxyV6 != [ ]) ''
      ip6 saddr { ${lib.concatStringsSep ", " proxyV6} } tcp dport ${proxyPort} accept
    ''
  );

  # Database names end up in SQL (ALTER DATABASE "<name>") and in DSNs
  # (key=value, space separated): allow plain identifiers only
  dbName = types.strMatching "[a-zA-Z_][a-zA-Z0-9_-]{0,62}";

  # Local PostgreSQL (database.createLocally): a static user, because peer
  # authentication needs a role name that matches a stable system user.
  db = cfg.database;
  dbUser = "netbird-server";
  dbNames = [
    db.names.store
    db.names.activity
    db.names.auth
  ];
  # Unix socket and peer authentication, no password. sslmode=disable because
  # the embedded IdP (Dex) defaults to verify-full otherwise.
  dbDsn = name: "host=/run/postgresql user=${dbUser} dbname=${name} sslmode=disable";

  # netbird-server-admin: `netbird-server admin …` in a transient unit with the
  # service's user, state directory, credentials and environment. Idea and
  # approach from tioan/nixos-netbird-server; a transient unit instead of
  # runuser, because the default DynamicUser has no fixed UID. The rendered
  # configuration lives in the unit's own runtime directory and is removed
  # when the command ends.
  # systemd sandboxing of netbird-server and netbird-server-admin
  # (DynamicUser implies ProtectSystem=strict, NoNewPrivileges, RestrictSUIDSGID
  # and RemoveIPC, among others; they are set explicitly for the static user)
  hardening = {
    DevicePolicy = "closed";
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    NoNewPrivileges = true;
    PrivateDevices = true;
    PrivateMounts = true;
    PrivateTmp = true; # the GeoLite download uses os.TempDir()
    ProcSubset = "pid";
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHome = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    ProtectSystem = "strict";
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK"
      "AF_UNIX" # PostgreSQL via socket
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
    # No "~@resources": Go raises RLIMIT_NOFILE with setrlimit at startup.
    # Denied calls return EPERM instead of killing the process.
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
    SystemCallErrorNumber = "EPERM";
  };

  # attribute set -> systemd-run --property arguments (one per list element)
  toProperties = lib.mapAttrsToList (
    n: v:
    if lib.isList v then
      map (x: "--property=${n}=${x}") v
    else if lib.isBool v then
      [ "--property=${n}=${if v then "yes" else "no"}" ]
    else
      [ "--property=${n}=${toString v}" ]
  );

  adminArgs = [
    "--quiet"
    "--pipe"
    "--wait"
    "--collect"
    "--expand-environment=no"
    "--property=User=${dbUser}"
  ]
  ++ (
    if db.createLocally then
      [
        "--property=Group=${dbUser}"
        "--property=After=postgresql-setup.service"
      ]
    else
      [ "--property=DynamicUser=yes" ]
  )
  ++ [
    "--property=StateDirectory=netbird-server"
    "--property=StateDirectoryMode=0700"
    "--property=WorkingDirectory=${stateDir}"
    "--property=RuntimeDirectoryMode=0700"
    "--property=UMask=0077"
    # fixed description: the arguments (which may contain a password) would
    # otherwise appear in the journal as the unit's description
    "--description=netbird-server-admin"
  ]
  ++ lib.concatLists (
    toProperties (
      hardening
      // {
        CapabilityBoundingSet = [ "" ];
        PrivateUsers = true;
      }
    )
  )
  ++ map (s: "--property=LoadCredential=${s.name}:${s.file}") secretList
  ++ lib.optional (cfg.environmentFile != null) "--property=EnvironmentFile=${cfg.environmentFile}"
  ++ lib.mapAttrsToList (n: v: "--setenv=${n}=${v}") cfg.environment;

  adminRun = pkgs.writeShellScript "netbird-server-admin-run" ''
    set -euo pipefail
    ${renderScript} "$CREDENTIALS_DIRECTORY" "$RUNTIME_DIRECTORY/config.yaml"
    exec ${lib.getExe' cfg.package "netbird-server"} --config "$RUNTIME_DIRECTORY/config.yaml" admin "$@"
  '';

  adminCommand = pkgs.writeShellScriptBin "netbird-server-admin" ''
    set -euo pipefail
    if [ "$(id -u)" -ne 0 ]; then
      echo "netbird-server-admin: run as root" >&2
      exit 1
    fi
    name="netbird-server-admin-$$"
    # audit trail: who ran which subcommand (only plain words, never options
    # or values, which may contain secrets)
    words=""
    for a in "''${@:1:2}"; do
      if [[ "$a" =~ ^[a-z][a-z-]*$ ]]; then words="$words $a"; fi
    done
    ${pkgs.util-linux}/bin/logger -t netbird-server-admin -- \
      "run by ''${SUDO_USER:-$(${pkgs.coreutils}/bin/id -un)}:$words"
    exec ${config.systemd.package}/bin/systemd-run \
      --unit="$name" --property=RuntimeDirectory="$name" \
      ${lib.escapeShellArgs adminArgs} \
      -- ${adminRun} "$@"
  '';

  # Caddy in front (caddy.enable); works with or without the server on this host
  cad = cfg.caddy;
  caddyBackend =
    if cad.backend != null then
      cad.backend
    else
      "127.0.0.1:${toString (if listenPort == null then 8080 else listenPort)}";
  dashboardDrv = config.services.netbird.server.dashboard.finalDrv;
  dashDefault = lib.mkOverride 900;
  caddyConfig = ''
    ${lib.optionalString cad.securityHeaders ''
      header {
        Strict-Transport-Security "max-age=31536000"
        X-Content-Type-Options "nosniff"
        X-Frame-Options "SAMEORIGIN"
        Referrer-Policy "strict-origin-when-cross-origin"
        -Server
      }
    ''}
    ${lib.optionalString cad.blockSetup ''
      # The owner setup is open until an owner exists: create the owner on the
      # server itself. A handle with a path matcher runs before the named ones.
      handle /api/setup {
        respond 403
      }
    ''}
    # gRPC (management, signal) over HTTP/2 without TLS
    @netbird_grpc header Content-Type application/grpc*
    handle @netbird_grpc {
      reverse_proxy h2c://${caddyBackend}
    }

    # relay, WebSocket proxy, REST API, embedded IdP
    @netbird_backend path /relay* /ws-proxy/* /api/* /oauth2/*
    handle @netbird_backend {
      reverse_proxy ${caddyBackend}
    }

    ${
      if cad.dashboard then
        ''
          # everything else: dashboard (static files)
          handle {
            root * ${dashboardDrv}
            try_files {path} {path}.html {path}index.html {path}/index.html =404
            file_server
          }
        ''
      else
        ''
          handle {
            respond 404
          }
        ''
    }
  '';
in
{
  options.services.netbird.combined = {
    enable = lib.mkEnableOption ''
      NetBird's combined server (`netbird-server`): management, signal, relay,
      STUN and the embedded identity provider in a single process
    '';

    package = lib.mkPackageOption pkgs "netbird-combined" { };

    domain = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "netbird.example.com";
      description = ''
        Public domain of the server, as reached through the TLS reverse proxy.
        When set, provides defaults for `settings.server.exposedAddress`,
        `settings.server.auth.issuer` and the dashboard redirect URIs.
      '';
    };

    settings = mkOption {
      description = ''
        Configuration of `netbird-server`, written as its `config.yaml`
        (see <https://docs.netbird.io/selfhosted/maintenance/configuration-files>
        and `combined/config.yaml.example` in the NetBird sources).

        Do not put secrets here, they would end up in the world-readable Nix
        store. Use [](#opt-services.netbird.combined.secretFiles) instead.
      '';
      default = { };
      type = types.submodule {
        freeformType = json.type;
        options.server = mkOption {
          default = { };
          description = "The `server` section of the configuration.";
          type = types.submodule {
            freeformType = json.type;
            options = {
              listenAddress = mkOption {
                type = types.str;
                default = ":8080";
                description = ''
                  Address of the main HTTP/gRPC (h2c) listener. Note that
                  netbird-server binds the port on all addresses, the host part is
                  ignored. It also opens a legacy gRPC listener on port 33073.
                  A port below 1024 grants the service `CAP_NET_BIND_SERVICE`.
                '';
              };
              exposedAddress = mkOption {
                type = types.nullOr types.str;
                default = if cfg.domain != null then "https://${cfg.domain}:443" else null;
                defaultText = lib.literalExpression ''"https://''${domain}:443"'';
                example = "https://netbird.example.com:443";
                description = "Public address peers connect to (`protocol://host:port`).";
              };
              dataDir = mkOption {
                type = types.str;
                default = stateDir;
                readOnly = true;
                description = "Data directory (fixed, managed by systemd `StateDirectory`).";
              };
              stunPorts = mkOption {
                type = types.listOf types.port;
                default = [ 3478 ];
                description = "UDP ports of the embedded STUN server.";
              };
              metricsPort = mkOption {
                type = types.port;
                default = 9090;
                description = "Port of the Prometheus metrics endpoint (bound on all addresses).";
              };
              disableGeoliteUpdate = mkOption {
                type = types.bool;
                default = true;
                description = ''
                  Use the GeoLite databases already present in the data directory
                  instead of checking online for a newer version at every start.
                  With upstream's default (`false`) netbird-server exits when the
                  download site is unreachable, so the service would not start
                  without internet access. Missing databases are still downloaded
                  (first start). To refresh them, delete the `GeoLite2-City_*.mmdb`
                  and `geonames_*.db` files in the data directory and restart the
                  service. Set the environment variable `NB_DISABLE_GEOLOCATION=true`
                  to turn geolocation off entirely.
                '';
              };
              disableAnonymousMetrics = mkOption {
                type = types.bool;
                default = true;
                description = ''
                  Do not send anonymous usage statistics to `metrics.netbird.io`.
                  Upstream sends them by default every 12 hours: counts of
                  accounts, users, peers, rules and similar, the version and an
                  installation ID; the receiver also sees the server's address.
                  Off by default here (privacy by default, GDPR Art. 25); set to
                  `false` to support NetBird with these statistics.
                '';
              };
              reverseProxy = mkOption {
                default = { };
                description = "Reverse proxy in front of the server.";
                type = types.submodule {
                  freeformType = json.type;
                  options.trustedPeers = mkOption {
                    type = types.listOf types.str;
                    default =
                      if cfg.proxyAddresses != [ ] then
                        cfg.proxyAddresses
                      else
                        [
                          "127.0.0.1/32"
                          "::1/128"
                        ];
                    defaultText = lib.literalExpression ''
                      if proxyAddresses != [ ] then proxyAddresses else [ "127.0.0.1/32" "::1/128" ]
                    '';
                    example = [ "10.0.0.2/32" ];
                    description = ''
                      Addresses (CIDRs) of the reverse proxy. Only connections from
                      these addresses may set `X-Forwarded-For` and `X-Real-IP`.
                      netbird-server itself trusts every source when the list is
                      empty, so the default only trusts a proxy on the same host,
                      or the addresses in
                      [](#opt-services.netbird.combined.proxyAddresses).
                    '';
                  };
                };
              };
              healthcheckAddress = mkOption {
                type = types.str;
                default = "127.0.0.1:9000";
                description = "Address of the health check endpoint.";
              };
              logLevel = mkOption {
                type = types.enum [
                  "panic"
                  "fatal"
                  "error"
                  "warn"
                  "info"
                  "debug"
                  "trace"
                ];
                default = "info";
                description = "Log level for all components.";
              };
              logFile = mkOption {
                type = types.str;
                default = "console";
                description = ''`"console"` logs to the journal; anything else is a file path.'';
              };
              auth = mkOption {
                default = { };
                description = "Embedded identity provider (Dex). It is always enabled.";
                type = types.submodule {
                  freeformType = json.type;
                  options = {
                    issuer = mkOption {
                      type = types.nullOr types.str;
                      default = if cfg.domain != null then "https://${cfg.domain}/oauth2" else null;
                      defaultText = lib.literalExpression ''"https://''${domain}/oauth2"'';
                      description = "OIDC issuer URL of the embedded IdP.";
                    };
                    signKeyRefreshEnabled = mkOption {
                      type = types.bool;
                      default = true;
                      description = "Refresh the IdP signing keys periodically.";
                    };
                    dashboardRedirectURIs = mkOption {
                      type = types.listOf types.str;
                      default = lib.optionals (cfg.domain != null) [
                        "https://${cfg.domain}/nb-auth"
                        "https://${cfg.domain}/nb-silent-auth"
                      ];
                      defaultText = lib.literalExpression ''[ "https://''${domain}/nb-auth" "https://''${domain}/nb-silent-auth" ]'';
                      description = "OAuth2 redirect URIs of the dashboard.";
                    };
                    cliRedirectURIs = mkOption {
                      type = types.listOf types.str;
                      default = [ "http://localhost:53000/" ];
                      description = "OAuth2 redirect URIs of the CLI (`netbird up`).";
                    };
                  };
                };
              };
              store = mkOption {
                default = { };
                description = "Main store.";
                type = types.submodule {
                  freeformType = json.type;
                  options.engine = mkOption {
                    type = types.enum [
                      "sqlite"
                      "postgres"
                    ];
                    default = "sqlite";
                    description = "Store engine.";
                  };
                };
              };
            };
          };
        };
      };
      example = lib.literalExpression ''
        {
          server = {
            reverseProxy = {
              trustedHTTPProxies = [ "10.0.0.2/32" ];
              trustedPeers = [ "10.0.0.2/32" ];
            };
            disableAnonymousMetrics = true;
          };
        }
      '';
    };

    secretFiles = mkOption {
      type = types.attrsOf types.externalPath;
      default = { };
      example = {
        "server.authSecret" = "/run/secrets/netbird/auth-secret";
        "server.store.encryptionKey" = "/run/secrets/netbird/store-encryption-key";
        "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
      };
      description = ''
        Configuration values read from files, keyed by their dot-separated
        path in the configuration. The files are passed to the service with
        `LoadCredential=` (so they may stay readable by root only) and merged
        into the configuration in the runtime directory before every start.
        Trailing newlines are stripped.

        `server.authSecret` (relay credential signing, any string) and
        `server.store.encryptionKey` (base64 of exactly 32 bytes, e.g.
        `openssl rand -base64 32`) are required. Without a persistent store key
        netbird-server generates a new one at every start, which makes
        previously encrypted data unreadable.

        `server.auth.owner.password` (initial owner, optional) must contain a
        bcrypt hash, not the password itself; the service refuses to start
        otherwise.

        The service also refuses to start if a secret file is empty or the
        store key is not base64 of exactly 32 bytes, instead of letting
        netbird-server silently generate a new store key.
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr types.externalPath;
      default = null;
      example = "/run/secrets/netbird-server.env";
      description = ''
        Environment file for the service, e.g. for
        `NB_IDP_SESSION_COOKIE_ENCRYPTION_KEY`. Since NetBird 0.83 also
        `NB_AUTH_SECRET` is read from the environment. The store key must still
        be set in [](#opt-services.netbird.combined.secretFiles), where it is
        checked before every start; a `NB_STORE_ENCRYPTION_KEY` here would
        override it without that check.
      '';
    };

    environment = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = {
        NB_DISABLE_GEOLOCATION = "true";
      };
      description = "Extra (non-secret) environment variables for the service.";
    };

    openFirewall = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Open the ports clients need. With
        [](#opt-services.netbird.combined.caddy.enable): 80 and 443 (TCP),
        also on a proxy host that does not run the server; port 8080 stays
        closed. Where the server runs: the STUN ports (UDP), and without Caddy
        the main listen port (TCP), with
        [](#opt-services.netbird.combined.proxyAddresses) set only for those
        addresses, otherwise for everyone (warning). The legacy port 33073
        and the metrics port stay closed.
      '';
    };

    proxyAddresses = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "10.0.0.2/32" ];
      description = ''
        Addresses (CIDRs) of a reverse proxy on another host. The main listen
        port is opened in the firewall for these addresses only (iptables or
        nftables, whichever the firewall uses), and they become the default of
        `settings.server.reverseProxy.trustedPeers`. Not needed when the proxy
        runs on the same host.
      '';
    };

    adminCommand = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Install `netbird-server-admin` (root only), which runs
        `netbird-server admin …` with the service's user, configuration and
        secrets. Examples: `netbird-server-admin user change-password --email
        <owner> --password-file -` (reset a forgotten password),
        `netbird-server-admin mfa status`, `netbird-server-admin token list`.
      '';
    };

    setupPat = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Let the owner setup (`POST /api/setup` with `"create_pat": true`)
        return a personal access token, for example to manage policies with
        the NetBird Terraform provider afterwards (`NB_SETUP_PAT_ENABLED`). The setup
        only works once, until an owner exists. A token can also be created in
        the dashboard later, so this is only needed for setups without it.
      '';
    };

    database = {
      createLocally = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Use PostgreSQL on this host for the main store, the activity events
          and the embedded IdP: creates the databases and a role for the
          service, which connects over the Unix socket with peer
          authentication, so no password is needed. The access log follows
          the main store.

          The service then runs as the static user `netbird-server` instead of
          a dynamic one. Switching an existing installation from SQLite does
          not migrate its data.
        '';
      };
      names = {
        store = mkOption {
          type = dbName;
          default = dbUser;
          description = "Database of the main store (owned by the service).";
        };
        activity = mkOption {
          type = dbName;
          default = "${dbUser}-events";
          description = "Database of the activity events.";
        };
        auth = mkOption {
          type = dbName;
          default = "${dbUser}-auth";
          description = "Database of the embedded identity provider.";
        };
      };
    };

    caddy = {
      enable = lib.mkEnableOption ''
        a Caddy virtual host in front of the server, with the routes the
        combined server needs (gRPC over h2c, relay WebSocket, API, embedded
        IdP) and optionally the dashboard. Also works on a separate proxy host
        without the server: then set
        [](#opt-services.netbird.combined.caddy.backend)
      '';
      virtualHost = mkOption {
        type = types.nullOr types.str;
        default = cfg.domain;
        defaultText = lib.literalExpression "domain";
        example = "netbird.example.com";
        description = ''
          Name of the Caddy virtual host. Caddy gets a certificate for it
          through ACME unless you configure `tls` in
          `services.caddy.virtualHosts.<name>.extraConfig`.
        '';
      };
      backend = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "10.0.0.3:8080";
        description = ''
          Address of netbird-server (`host:port`). Defaults to the local
          server on `127.0.0.1` and the port of `settings.server.listenAddress`.
          On a separate proxy host, set it and add the proxy's address to
          [](#opt-services.netbird.combined.proxyAddresses) on the server.
        '';
      };
      dashboard = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Serve the dashboard (`services.netbird.server.dashboard`, static
          files) on the same virtual host, configured for the embedded IdP.
        '';
      };
      blockSetup = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Answer `/api/setup` with 403. The owner setup is open to anyone until
          an owner exists; create the owner on the server itself instead.
        '';
      };
      securityHeaders = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Send `Strict-Transport-Security`, `X-Content-Type-Options`,
          `X-Frame-Options: SAMEORIGIN` and `Referrer-Policy`, and remove the
          `Server` header.
        '';
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = srv.exposedAddress != null;
          message = "services.netbird.combined: set `domain` or `settings.server.exposedAddress`.";
        }
        {
          assertion = srv.auth.issuer != null;
          message = "services.netbird.combined: set `domain` or `settings.server.auth.issuer`.";
        }
        {
          assertion = listenPort != null && listenPort >= 1 && listenPort <= 65535;
          message = "services.netbird.combined: `settings.server.listenAddress` must end in `:<port>` with a port from 1 to 65535.";
        }
        {
          assertion =
            hasExternalRelay
            || hasSecret "server.authSecret"
            || (lib.versionAtLeast cfg.package.version "0.83" && cfg.environmentFile != null);
          message = ''
            services.netbird.combined: the embedded relay needs `secretFiles."server.authSecret"`
            (NB_AUTH_SECRET in environmentFile only works with NetBird >= 0.83, package is ${cfg.package.version}).
          '';
        }
        {
          # always required, also with NetBird >= 0.83: the module can only
          # check a key it renders itself; a NB_STORE_ENCRYPTION_KEY missing
          # from environmentFile would make netbird-server generate a new key
          # (EnsureEncryptionKey) and encrypted data unreadable
          assertion = hasSecret "server.store.encryptionKey";
          message = ''
            services.netbird.combined: set `secretFiles."server.store.encryptionKey"`
            (base64 of 32 bytes). Without it a new key is generated at every start and
            encrypted data becomes unreadable. This is also required with NetBird >= 0.83,
            where NB_STORE_ENCRYPTION_KEY could come from environmentFile: the module can
            only check a key from secretFiles.
          '';
        }
        {
          assertion = leakedSecrets == [ ];
          message = ''
            services.netbird.combined: secrets in `settings` would end up in the Nix store:
            ${lib.concatMapStringsSep ", " (p: "server." + lib.concatStringsSep "." p) leakedSecrets}.
            Use `secretFiles` instead.
          '';
        }
        {
          assertion = leakedEnv == [ ];
          message = ''
            services.netbird.combined: secrets in `environment` would end up in the Nix store:
            ${lib.concatStringsSep ", " leakedEnv}. Use `environmentFile` instead.
          '';
        }
        {
          assertion = badSecretPaths == [ ];
          message = ''
            services.netbird.combined: `secretFiles` keys must be dot-separated identifiers
            (e.g. "server.authSecret"): ${lib.concatStringsSep ", " badSecretPaths}
          '';
        }
        {
          assertion = badCidrs == [ ];
          message = ''
            services.netbird.combined: reverseProxy.trustedHTTPProxies/trustedPeers must be CIDRs
            (netbird-server silently drops invalid entries): ${lib.concatStringsSep ", " badCidrs}
          '';
        }
        {
          assertion = badProxyAddresses == [ ];
          message = ''
            services.netbird.combined: proxyAddresses must be CIDRs (e.g. "10.0.0.2/32"):
            ${lib.concatStringsSep ", " badProxyAddresses}
          '';
        }
        {
          assertion = !db.createLocally || srv.store.engine == "postgres";
          message = "services.netbird.combined: database.createLocally needs settings.server.store.engine = \"postgres\".";
        }
        {
          assertion =
            !(config.services.netbird.server.management.enable || config.services.netbird.server.signal.enable);
          message = "services.netbird.combined replaces services.netbird.server.{management,signal}; do not enable both.";
        }
      ];

      warnings =
        lib.optional (!config.networking.firewall.enable && (cfg.openFirewall || cfg.proxyAddresses != [ ]))
          ''
            services.netbird.combined: openFirewall and proxyAddresses only add rules to the NixOS firewall,
            which is disabled (networking.firewall.enable = false). Port 8080 (plain HTTP and gRPC) is then
            reachable from every address that can route to this host. Enable the firewall or restrict the
            port elsewhere.
          ''
        ++
          lib.optional (cfg.openFirewall && cfg.proxyAddresses == [ ] && !cad.enable && listenPort != null)
            ''
              services.netbird.combined: openFirewall opens port ${toString listenPort} (plain HTTP and gRPC, no TLS)
              to every address, bypassing any reverse proxy; /api/setup is reachable there until an owner
              exists. Use caddy.enable, or set proxyAddresses to the address of your reverse proxy.
            ''
        ++ lib.optional ((rp.trustedPeers or [ ]) == [ ]) ''
          services.netbird.combined: settings.server.reverseProxy.trustedPeers is empty, so netbird-server
          trusts X-Forwarded-For from every client (0.0.0.0/0). Set it to the address of your reverse proxy.
        ''
        ++ lib.optional (lib.elem srv.logLevel [
          "debug"
          "trace"
        ]) "services.netbird.combined: log level ${srv.logLevel} logs the first characters of NB_* secrets."
        ++ lib.optional (unknownSecretPaths != [ ]) ''
          services.netbird.combined: `secretFiles` contains keys that are not known secret fields of
          netbird-server: ${lib.concatStringsSep ", " unknownSecretPaths}. netbird-server ignores unknown
          fields silently; check for typos.
        ''
        ++ lib.optional (defaultRoutes != [ ]) ''
          services.netbird.combined: ${lib.concatStringsSep ", " defaultRoutes} in proxyAddresses or
          reverseProxy trusts X-Forwarded-For from every client, which lets clients fake their address.
          Use the address of your reverse proxy.
        ''
        ++ lib.optional (stunsWithPassword != [ ]) ''
          services.netbird.combined: settings.server.stuns contains passwords; they end up in the
          world-readable Nix store.
        '';

      environment.systemPackages = lib.optional cfg.adminCommand adminCommand;

      systemd.services.netbird-server = {
        description = "NetBird combined server (management, signal, relay, STUN, IdP)";
        documentation = [ "https://docs.netbird.io/selfhosted/maintenance/configuration-files" ];
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        environment = cfg.environment // lib.optionalAttrs cfg.setupPat { NB_SETUP_PAT_ENABLED = "true"; };
        after = [ "network-online.target" ] ++ lib.optional db.createLocally "postgresql-setup.service";
        requires = lib.optional db.createLocally "postgresql-setup.service";

        unitConfig = {
          StartLimitIntervalSec = 60;
          StartLimitBurst = 5;
        };

        serviceConfig = {
          # Render the configuration with the secrets; %d = $CREDENTIALS_DIRECTORY
          ExecStartPre = "${renderScript} %d ${runtimeConfig}";
          ExecStart = "${lib.getExe' cfg.package "netbird-server"} --config ${runtimeConfig}";
          LoadCredential = map (s: "${s.name}:${s.file}") secretList;
          EnvironmentFile = lib.mkIf (cfg.environmentFile != null) [ cfg.environmentFile ];

          Restart = "on-failure";
          RestartSec = "5s";

          DynamicUser = !db.createLocally;
          User = lib.mkIf db.createLocally dbUser;
          Group = lib.mkIf db.createLocally dbUser;
          StateDirectory = "netbird-server";
          StateDirectoryMode = "0700";
          RuntimeDirectory = "netbird-server";
          RuntimeDirectoryMode = "0700";
          WorkingDirectory = stateDir;
          UMask = "0077";

          # Hardening, shared with netbird-server-admin (see `hardening` above)
          CapabilityBoundingSet = if needsPrivPort then [ "CAP_NET_BIND_SERVICE" ] else [ "" ];
          AmbientCapabilities = lib.optionals needsPrivPort [ "CAP_NET_BIND_SERVICE" ];
          # Own user namespace; not combinable with CAP_NET_BIND_SERVICE (port < 1024),
          # the capability would only apply inside the namespace.
          PrivateUsers = !needsPrivPort;
        }
        // hardening;
      };

      networking.firewall = lib.mkMerge [
        (lib.mkIf cfg.openFirewall {
          # with Caddy on this host, clients use 80/443 (opened in the Caddy
          # part below) and port 8080 stays closed; otherwise 8080 for
          # everyone unless proxyAddresses limits it
          allowedTCPPorts = lib.optional (
            !cad.enable && listenPort != null && cfg.proxyAddresses == [ ]
          ) listenPort;
          allowedUDPPorts = srv.stunPorts;
        })
        (lib.mkIf (cfg.proxyAddresses != [ ] && listenPort != null) {
          extraCommands = lib.mkIf (!config.networking.nftables.enable) proxyIptables;
          extraInputRules = lib.mkIf config.networking.nftables.enable proxyNftables;
        })
      ];

      # Local PostgreSQL
      services.netbird.combined.settings.server = lib.mkIf db.createLocally {
        store = {
          engine = lib.mkDefault "postgres";
          dsn = lib.mkDefault (dbDsn db.names.store);
        };
        activityStore = {
          engine = lib.mkDefault "postgres";
          dsn = lib.mkDefault (dbDsn db.names.activity);
        };
        authStore = {
          engine = lib.mkDefault "postgres";
          dsn = lib.mkDefault (dbDsn db.names.auth);
        };
      };
      users.users.${dbUser} = lib.mkIf db.createLocally {
        isSystemUser = true;
        group = dbUser;
      };
      users.groups.${dbUser} = lib.mkIf db.createLocally { };
      services.postgresql = lib.mkIf db.createLocally {
        enable = true;
        ensureDatabases = dbNames;
        ensureUsers = [
          {
            name = dbUser;
            ensureDBOwnership = lib.elem dbUser dbNames;
          }
        ];
      };
      # ensureDBOwnership only covers the database named like the role; hand
      # over the others the same way (idea from tioan/nixos-netbird-server)
      systemd.services.postgresql-setup.postStart = lib.mkIf db.createLocally (
        lib.concatMapStrings (name: ''
          psql -tAc 'ALTER DATABASE "${name}" OWNER TO "${dbUser}"'
        '') (lib.remove dbUser dbNames)
      );
    })

    (lib.mkIf cad.enable {
      assertions = [
        {
          assertion = cad.virtualHost != null;
          message = "services.netbird.combined.caddy: set `domain` or `caddy.virtualHost`.";
        }
        {
          assertion = cfg.enable || cad.backend != null;
          message = "services.netbird.combined.caddy: without the server on this host, set `caddy.backend`.";
        }
        {
          assertion = !cad.dashboard || cfg.domain != null;
          message = "services.netbird.combined.caddy.dashboard needs `domain` (for the dashboard's OIDC settings).";
        }
      ];

      # 80/443 for Caddy, also on a proxy host without the server
      networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [
        80
        443
      ];

      services.caddy = {
        enable = true;
        virtualHosts.${cad.virtualHost}.extraConfig = caddyConfig;
      };

      # Dashboard: static files only, configured for the embedded IdP. The
      # dashboard module sets its own defaults with mkDefault; dashDefault
      # wins over those and still yields to plain definitions.
      services.netbird.server.dashboard = lib.mkIf cad.dashboard {
        enable = true;
        enableNginx = false;
        managementServer = dashDefault "https://${cfg.domain}";
        settings = {
          AUTH_AUTHORITY = dashDefault "https://${cfg.domain}/oauth2";
          # the combined server expects the client ID "netbird-dashboard"
          AUTH_AUDIENCE = dashDefault "netbird-dashboard";
          AUTH_CLIENT_ID = dashDefault "netbird-dashboard";
          AUTH_SUPPORTED_SCOPES = dashDefault "openid profile email groups";
          AUTH_REDIRECT_URI = dashDefault "/nb-auth";
          AUTH_SILENT_REDIRECT_URI = dashDefault "/nb-silent-auth";
          USE_AUTH0 = dashDefault false;
        };
      };
    })
  ];

  meta = {
    doc = ./combined.md;
    # TODO before submitting: add at least one maintainer (lib.maintainers.<handle>)
    maintainers = [ ];
  };
}
