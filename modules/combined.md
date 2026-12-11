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
{
  services.netbird.combined = {
    enable = true;
    domain = "netbird.example.com";
    secretFiles = {
      # any string
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      # base64 of exactly 32 bytes: openssl rand -base64 32
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      # base64 of 16, 24 or 32 bytes
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    # Caddy on this host: TLS through ACME, the routes below, the dashboard,
    # security headers and /api/setup blocked
    caddy.enable = true;
    # with Caddy on this host: 80/443 tcp and 3478/udp; 8080 stays closed
    openFirewall = true;
  };
}
```

[](#opt-services.netbird.combined.caddy.enable) creates a virtual host for
`domain` with these routes:

| Request | Goes to |
|---|---|
| `/api/setup` | 403 ([](#opt-services.netbird.combined.caddy.blockSetup)) |
| `Content-Type: application/grpc*` (management, signal) | netbird-server over h2c |
| `/relay*`, `/ws-proxy/*`, `/api/*`, `/oauth2/*` | netbird-server over HTTP |
| everything else | the dashboard (`services.netbird.server.dashboard`, static files), or 404 with [](#opt-services.netbird.combined.caddy.dashboard) disabled |

With another reverse proxy, configure the same routes; gRPC needs HTTP/2
towards netbird-server, the relay needs WebSocket. Do not set a read or idle
timeout on these routes: management and signal are long-lived gRPC streams.

### Reverse proxy on another host {#module-services-netbird-combined-proxy-host}

On the proxy host, the Caddy part works without the server:

```nix
services.netbird.combined = {
  domain = "netbird.example.com";
  caddy = {
    enable = true;
    backend = "10.0.0.3:8080"; # address of netbird-server
  };
};
```

On the server host, [](#opt-services.netbird.combined.proxyAddresses) opens
port 8080 for the proxy only (with the iptables or nftables firewall) and
lets only the proxy set `X-Forwarded-For`:

```nix
services.netbird.combined = {
  # enable, domain and secretFiles as above, without caddy
  proxyAddresses = [ "10.0.0.2/32" ];
  openFirewall = true; # STUN; 8080 stays limited to proxyAddresses
};
```

Clients send STUN (UDP 3478) to the host of the domain, which is then the proxy;
forward UDP 3478 from there to the server.

### Creating the owner {#module-services-netbird-combined-owner}

Until an owner exists, `POST /api/setup` is open to anyone who reaches the
server and creates the owner account. The Caddy example therefore blocks this
path; create the owner on the server itself, for example over SSH:

```shell
curl -sf -X POST http://127.0.0.1:8080/api/setup \
  -H 'Content-Type: application/json' \
  -d '{"email":"admin@example.com","password":"…","name":"Admin"}'
```

Alternatively, leave the path open until the owner is created
([](#opt-services.netbird.combined.caddy.blockSetup) `= false`) and block it
afterwards.

With [](#opt-services.netbird.combined.setupPat), the setup also returns a
personal access token when the request contains `"create_pat": true` (and
optionally `"pat_expire_in": <days>`). It is meant for automation without the
dashboard, for example managing groups and policies with the
[NetBird Terraform provider](https://github.com/netbirdio/terraform-provider-netbird)
right after the installation. The token has the owner's
rights: store it like a password and let it expire.

Further identity providers (for example Keycloak or any generic OIDC provider) are added
in the dashboard under *Settings → Identity Providers*; they sit behind the
embedded Dex, which cannot be replaced.

### Administration {#module-services-netbird-combined-admin}

With [](#opt-services.netbird.combined.adminCommand) (on by default), root can
run `netbird-server-admin`, which runs `netbird-server admin …` in a transient
systemd unit with the service's user, configuration and secrets, for example:

```shell
netbird-server-admin user change-password --email admin@example.com --password-file -
netbird-server-admin mfa status
netbird-server-admin token list
```

## Secrets {#module-services-netbird-combined-secrets}

Do not put secrets into [](#opt-services.netbird.combined.settings): it is
written to the world-readable Nix store. Use
[](#opt-services.netbird.combined.secretFiles) instead. Its files are passed with
`LoadCredential=` and merged into the configuration in `/run/netbird-server`
before every start. NetBird 0.82 reads `server.authSecret` and
`server.store.encryptionKey` only from the configuration file; since 0.83
`server.authSecret` can also come from
[](#opt-services.netbird.combined.environmentFile) (`NB_AUTH_SECRET`). The store
key always comes from `secretFiles`, because only there it is checked before
every start.

The secrets can be created with `openssl rand -base64 32` (one value per file)
and deployed with a secret manager such as
[sops-nix](https://github.com/Mic92/sops-nix) or
[agenix](https://github.com/ryantm/agenix). Keep
`server.store.encryptionKey` together with your backups: if it is lost, the
encrypted fields of the database (for example user e-mail addresses and names)
become unreadable.

`server.auth.owner.password`, if used, must contain a bcrypt hash, for example
from `nix-shell -p apacheHttpd --run 'htpasswd -nBC 12 ""' | cut -d: -f2`
(asks for the password, so it does not end up in the shell history). The
service refuses to start with a plaintext value.

Before every start the module also checks that no secret file is empty and that
`server.store.encryptionKey` decodes to 32 bytes. netbird-server itself would
replace an empty store key with a new random one. Secret-looking variables
(`NB_*SECRET*`, `NB_*ENCRYPTION_KEY*`, `NB_*PASSWORD*`, `NB_*TOKEN*` and DSNs with
a password) are rejected in [](#opt-services.netbird.combined.environment),
which ends up in the Nix store as well.

## PostgreSQL {#module-services-netbird-combined-postgresql}

By default the stores are SQLite files in the data directory. With
[](#opt-services.netbird.combined.database.createLocally), the main store, the
activity events and the embedded IdP use PostgreSQL on the same host:

```nix
services.netbird.combined.database.createLocally = true;
```

The module enables `services.postgresql`, creates the databases
`netbird-server`, `netbird-server-events` and `netbird-server-auth` owned by
the role `netbird-server`, and sets the DSNs. The connection uses the Unix
socket with peer authentication, so there is no password. The access log
follows the main store. Because peer authentication needs a stable user name,
the service then runs as the static system user `netbird-server` instead of a
`DynamicUser`.

Switching an existing installation from SQLite does not migrate its data.
For an external PostgreSQL server, set the DSNs yourself; a DSN with a password
belongs in [](#opt-services.netbird.combined.secretFiles)
(`"server.store.dsn"`, `"server.activityStore.dsn"`, `"server.authStore.dsn"`).

## Monitoring {#module-services-netbird-combined-monitoring}

netbird-server serves Prometheus metrics on port 9090 (`/metrics`,
`settings.server.metricsPort`), on all addresses. The firewall keeps the port
closed; scrape it locally or open it for the monitoring host only:

```nix
services.prometheus.scrapeConfigs = [
  {
    job_name = "netbird-server";
    static_configs = [ { targets = [ "127.0.0.1:9090" ]; } ];
  }
];
```

For availability, check the unit state or
`https://<domain>/oauth2/.well-known/openid-configuration` (see the notes on
`/health` below).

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
file system) for a consistent copy. With
[](#opt-services.netbird.combined.database.createLocally) the directory is a
plain `/var/lib/netbird-server` and the data is in PostgreSQL: back up the three
databases (for example with `services.postgresqlBackup`). A backup is only
usable together with the store key from
[](#opt-services.netbird.combined.secretFiles).

## Security and privacy considerations {#module-services-netbird-combined-security}

What the module takes care of:

- Secrets never enter the Nix store (see above). The rendered configuration lives
  in `/run/netbird-server` (mode 0600) and is removed when the service stops.
- The service runs as a `DynamicUser` (a static user with a local
  PostgreSQL) without capabilities, in its own user namespace and with the
  usual systemd sandboxing
  (`systemd-analyze security` reports an exposure level of about 1.2).
  A `listenAddress` port below 1024 adds `CAP_NET_BIND_SERVICE` and disables
  `PrivateUsers=`.
- The Caddy part blocks `/api/setup` and sends `Strict-Transport-Security`,
  `X-Content-Type-Options`, `X-Frame-Options` and `Referrer-Policy`.
  `proxyAddresses` limits port 8080 to the reverse proxy.
- Evaluation fails for secrets in `settings` or `environment`, and for
  `reverseProxy` entries or `proxyAddresses` that are not CIDRs (netbird-server would drop them
  silently). It warns if `reverseProxy.trustedPeers` is empty, if the log level
  is `debug` or `trace` (secrets are partially logged), and about unknown
  `secretFiles` keys.

What is left to the administrator:

- With a reverse proxy on another host, set
  [](#opt-services.netbird.combined.proxyAddresses) (or
  `settings.server.reverseProxy.trustedPeers`) to its address. The default
  trusts only localhost; an empty list makes netbird-server accept
  `X-Forwarded-For` from every client (the module warns about that).
- With a reverse proxy other than the Caddy part, block `/api/setup` there:
  until an owner exists, anyone who reaches it can create the owner account.
- Keep the firewall enabled: the metrics port (9090) and the legacy gRPC port
  (33073, without TLS) listen on all addresses. With `openFirewall`, no
  `proxyAddresses` and no Caddy part, port 8080 is open to every source; the
  module warns about that, because clients could then bypass the proxy and
  reach `/api/setup` directly.
- netbird-server would send anonymous usage statistics (counts of accounts,
  peers, rules and similar, the version and an installation ID) to
  `metrics.netbird.io` every 12 hours. The module turns this off by default
  (`settings.server.disableAnonymousMetrics = true`); set it to `false` to
  send them. GeoLite databases are downloaded from `pkgs.netbird.io`.
- netbird-server stores, per peer, its connection address with country and
  city (from GeoLite), host name, operating system, serial number and last
  activity, and keeps an activity log without automatic expiry. See
  `docs/privacy-review.md` in the repository for the full data inventory.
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
- Logs: netbird-server logs to the journal, `netbird-server-admin` records
  who ran which subcommand (`journalctl -t netbird-server-admin`), and the
  Caddy part writes an access log with client addresses to
  `/var/log/caddy/access-<domain>.log`. Plan their retention.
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
