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
    openFirewall = true; # 8080/tcp for the proxy, 3478/udp for STUN
    secretFiles = {
      # any string
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      # base64 of exactly 32 bytes: openssl rand -base64 32
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    settings.server.reverseProxy = {
      # only the proxy may set X-Forwarded-For
      trustedHTTPProxies = [ "127.0.0.1/32" ];
      trustedPeers = [ "127.0.0.1/32" ];
    };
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

On the first visit of the dashboard, `/setup` creates the owner account. Further
identity providers (for example Keycloak or any generic OIDC provider) are added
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

Keep `server.store.encryptionKey` together with your backups. Without it, a new
key is generated at every start and the encrypted fields of the database (for
example user e-mail addresses and names) become unreadable.

`server.auth.owner.password`, if used, must contain a bcrypt hash, for example
from `htpasswd -nbBC 10 "" <password> | cut -d: -f2`. The service refuses to start
with a plaintext value.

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

- Set `settings.server.reverseProxy.trustedPeers` (and `trustedHTTPProxies`) to
  the address of the reverse proxy. Otherwise netbird-server accepts
  `X-Forwarded-For` from every client.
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
