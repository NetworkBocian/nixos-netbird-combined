# NetBird combined server {#module-services-netbird-combined}

Since version 0.65, NetBird ships a combined server, `netbird-server`, that runs
management, signal, relay (WebSocket), STUN and the embedded identity provider
(Dex) in a single process with one configuration file. This module runs it.
It is an alternative to [](#opt-services.netbird.server.enable), which runs
the older split architecture (separate management and signal services and Coturn).

## Quickstart {#module-services-netbird-combined-quickstart}

The server listens for HTTP and gRPC (h2c) on port 8080 and expects a reverse
proxy that terminates TLS on port 443. STUN (UDP 3478) is reached directly.

```nix
{ config, ... }:
{
  services.netbird.combined = {
    enable = true;
    domain = "netbird.example.com";
    # openFirewall = true opens 8080/tcp (for a proxy on another host) and the
    # STUN port; with the proxy on this host only STUN and the proxy are opened below
    secretFiles = {
      # any string
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      # base64 of exactly 32 bytes: openssl rand -base64 32
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      # base64 of 16, 24 or 32 bytes
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    # Only the reverse proxy may set X-Forwarded-For. The default,
    # [ "127.0.0.1/32" "::1/128" ], fits a proxy on the same host.
    # settings.server.reverseProxy.trustedPeers = [ "10.0.0.2/32" ];
  };

  networking.firewall = {
    allowedTCPPorts = [ 80 443 ];
    allowedUDPPorts = [ 3478 ];
  };

  # Dashboard: static files of the existing dashboard module, served by the proxy
  services.netbird.server.dashboard = {
    enable = true;
    enableNginx = false;
    managementServer = "https://netbird.example.com";
    settings = {
      AUTH_AUTHORITY = "https://netbird.example.com/oauth2";
      # the combined server expects the client ID "netbird-dashboard"
      AUTH_AUDIENCE = "netbird-dashboard";
      AUTH_CLIENT_ID = "netbird-dashboard";
      AUTH_SUPPORTED_SCOPES = "openid profile email groups";
      AUTH_REDIRECT_URI = "/nb-auth";
      AUTH_SILENT_REDIRECT_URI = "/nb-silent-auth";
      USE_AUTH0 = false;
    };
  };

  services.caddy.virtualHosts."netbird.example.com".extraConfig = ''
    # the owner setup is open until an owner exists; create the owner on the
    # server itself. A handle with a path matcher runs before the named ones below.
    handle /api/setup {
      respond 403
    }

    # gRPC (management, signal) over HTTP/2 without TLS
    @grpc header Content-Type application/grpc*
    handle @grpc {
      reverse_proxy h2c://127.0.0.1:8080
    }

    # relay, WebSocket proxy, REST API, embedded IdP
    @backend path /relay* /ws-proxy/* /api/* /oauth2/*
    handle @backend {
      reverse_proxy 127.0.0.1:8080
    }

    # everything else: dashboard
    handle {
      root * ${config.services.netbird.server.dashboard.finalDrv}
      try_files {path} {path}.html {path}index.html {path}/index.html =404
      file_server
    }
  '';
}
```

### Creating the owner {#module-services-netbird-combined-owner}

Until an owner exists, `POST /api/setup` is open to anyone who reaches the
server and creates the owner account. The Caddy example therefore blocks this
path; create the owner on the server itself, for example over SSH:

```shell
curl -sf -X POST http://127.0.0.1:8080/api/setup \
  -H 'Content-Type: application/json' \
  -d '{"email":"admin@example.com","password":"…","name":"Admin"}'
```

Alternatively, leave the path open until the owner is created and add the
block afterwards.

Further identity providers (for example Keycloak or any generic OIDC provider) are added
in the dashboard under *Settings → Identity Providers*; they sit behind the
embedded Dex, which cannot be replaced.

## Secrets {#module-services-netbird-combined-secrets}

Do not put secrets into [](#opt-services.netbird.combined.settings): it is
written to the world-readable Nix store. Use
[](#opt-services.netbird.combined.secretFiles) instead. Its files are passed with
`LoadCredential=` and merged into the configuration in `/run/netbird-server`
before every start. NetBird 0.82 reads `server.authSecret` and
`server.store.encryptionKey` only from the configuration file; since 0.83 they can
also come from [](#opt-services.netbird.combined.environmentFile)
(`NB_AUTH_SECRET`, `NB_STORE_ENCRYPTION_KEY`).

The secrets can be created with `openssl rand -base64 32` (one value per file)
and deployed with a secret manager such as sops-nix or agenix. Keep
`server.store.encryptionKey` together with your backups: if it is lost, the
encrypted fields of the database (for example user e-mail addresses and names)
become unreadable.

`server.auth.owner.password`, if used, must contain a bcrypt hash, for example
from `nix-shell -p apacheHttpd --run 'htpasswd -nBC 10 ""' | cut -d: -f2`
(asks for the password, so it does not end up in the shell history). The
service refuses to start with a plaintext value.

Before every start the module also checks that no secret file is empty and that
`server.store.encryptionKey` decodes to 32 bytes. netbird-server itself would
replace an empty store key with a new random one. Secret-looking variables
(`NB_*SECRET*`, `NB_*ENCRYPTION_KEY*`, `NB_*PASSWORD*`, `NB_*TOKEN*` and DSNs with
a password) are rejected in [](#opt-services.netbird.combined.environment),
which ends up in the Nix store as well.

## GeoLite databases {#module-services-netbird-combined-geolite}

By default, netbird-server checks online for newer GeoLite databases at every
start and exits if the download site is unreachable. This module sets
`settings.server.disableGeoliteUpdate = true`, so existing databases are used and
the service also starts without internet access. Missing databases are still
downloaded on the first start. To refresh them, delete `GeoLite2-City_*.mmdb`
and `geonames_*.db` in `/var/lib/netbird-server` and restart the service.
Set `NB_DISABLE_GEOLOCATION=true` in
[](#opt-services.netbird.combined.environment) to turn geolocation off.

## Backups {#module-services-netbird-combined-backups}

The state is in `/var/lib/netbird-server`. Because the service uses
`DynamicUser=`, this is a symlink to `/var/lib/private/netbird-server`; back up
the latter. With the default SQLite store, stop the service (or snapshot the
file system) for a consistent copy. A backup is only usable together with the
store key from [](#opt-services.netbird.combined.secretFiles).

## Security and privacy considerations {#module-services-netbird-combined-security}

What the module takes care of:

- Secrets never enter the Nix store (see above). The rendered configuration lives
  in `/run/netbird-server` (mode 0600) and is removed when the service stops.
- The service runs as a `DynamicUser` without capabilities, in its own user
  namespace and with the usual systemd sandboxing
  (`systemd-analyze security` reports an exposure level of about 1.2).
  A `listenAddress` port below 1024 adds `CAP_NET_BIND_SERVICE` and disables
  `PrivateUsers=`.
- Evaluation fails for secrets in `settings` or `environment`, and for
  `reverseProxy` entries that are not CIDRs (netbird-server would drop them
  silently). It warns if `reverseProxy.trustedPeers` is empty, if the log level
  is `debug` or `trace` (secrets are partially logged), and about unknown
  `secretFiles` keys.

What is left to the administrator:

- Set `settings.server.reverseProxy.trustedPeers` to the address of the
  reverse proxy if it does not run on the same host. The default trusts only
  localhost; an empty list makes netbird-server accept `X-Forwarded-For` from
  every client (the module warns about that).
- Block `/api/setup` at the reverse proxy (see the Caddy example): until an
  owner exists, anyone who reaches it can create the owner account.
- Keep the firewall enabled: the metrics port (9090) and the legacy gRPC port
  (33073, without TLS) listen on all addresses.
- netbird-server sends anonymous usage statistics (counts of accounts, peers,
  rules and similar, the version and an installation ID) to
  `metrics.netbird.io` unless `settings.server.disableAnonymousMetrics = true`.
  GeoLite databases are downloaded from `pkgs.netbird.io`.
- New accounts get a policy named `Default` that lets all peers reach each other.
  It cannot be disabled in the combined configuration; restrict or replace it in
  the dashboard under *Access Control*.
- The database stores personal data: user e-mail addresses and names (encrypted
  with the store key), peer names, operating systems, connection IP addresses,
  login times and the activity log. Backups of `/var/lib/netbird-server`
  contain all of it; treat them accordingly.
- The owner password is stored as a bcrypt hash, as required by the embedded
  Dex. Prefer an external identity provider with multi-factor authentication
  for daily use and keep the local owner as an emergency account
  (`settings.server.auth.localAuthDisabled = true` hides the local login).
- TLS is expected to be terminated by the reverse proxy. Serving TLS directly
  from netbird-server (`settings.server.tls`) is not covered by the module or
  its test.

## Notes {#module-services-netbird-combined-notes}

- netbird-server binds its ports on all addresses, the host part of
  `listenAddress` is ignored. It also opens a legacy gRPC port (33073), which
  [](#opt-services.netbird.combined.openFirewall) keeps closed.
- `/health` on the health check address reports `unhealthy` in the combined
  server (it counts dedicated relay listeners, which the combined server does not
  have). Use the unit state or `/oauth2/.well-known/openid-configuration` for
  monitoring instead.
- Clients that cannot reach the internet must know the management URL before
  their first login, for example with
  `services.netbird.clients.<name>.config.ManagementURL = { Scheme = "https"; Host = "netbird.example.com:443"; };`.
  Otherwise the daemon keeps dialing `api.netbird.io` and never asks for a login.
