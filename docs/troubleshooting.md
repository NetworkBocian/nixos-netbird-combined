# Troubleshooting

Problems seen while running the module, with NetBird 0.82 unless stated
otherwise.

## The server does not start

| Message in `journalctl -u netbird-server` | Cause | Fix |
|---|---|---|
| `secret file for <path> is empty` | a file in `secretFiles` is empty (for example a secret manager failed) | fill the file; the module refuses to start instead of letting netbird-server generate a new store key |
| `server.store.encryptionKey must be base64 of exactly 32 bytes` | wrong key format | `openssl rand -base64 32`; for an existing installation restore the original key instead |
| `server.auth.owner.password must be a single bcrypt hash` | plaintext owner password, or more than one line in the file | create a bcrypt hash, see the manual chapter |
| `FATL … geolocation … no such host`, then `start-limit-hit` | no internet access and `disableGeoliteUpdate = false` | keep the module's default `true`, or set `NB_DISABLE_GEOLOCATION=true` |
| fails right after setting `localAuthDisabled = true` | no other identity provider is configured | add one first, or set it back to `false` |

## Evaluation errors and warnings

| Message | Meaning |
|---|---|
| `… would end up in the Nix store` | a secret in `settings` or `environment`; move it to `secretFiles` or `environmentFile` |
| `… must be CIDRs` | an entry like `10.0.0.2` without `/32`, or an invalid one (`10.0.0.1/99`, `10.0.0.01/32`, `:::/64`); netbird-server would silently ignore it. IPv4-mapped IPv6 (`::ffff:10.0.0.1/128`) is not accepted either: write the IPv4 form |
| `openFirewall opens port 8080 … bypassing any reverse proxy` | without the Caddy part and without `proxyAddresses`, port 8080 is open to everyone; enable `caddy.enable` or set `proxyAddresses` |
| `… which is disabled (networking.firewall.enable = false)` | `openFirewall` and `proxyAddresses` only add rules to the NixOS firewall; without it, port 8080 is open to every address that can reach the host. Enable the firewall or block the port elsewhere |
| `trustedPeers is empty` | netbird-server would trust `X-Forwarded-For` from every client; set the reverse proxy address or keep the default |
| `secretFiles contains keys that are not known secret fields` | probably a typo; netbird-server ignores unknown fields |
| `log level debug … logs the first characters of NB_* secrets` | do not use debug logging in production |
| `proxyAddresses must be CIDRs` | write `10.0.0.2/32` instead of `10.0.0.2` |
| `without the server on this host, set caddy.backend` | the Caddy part runs on a proxy host: set `caddy.backend = "<server>:8080"` |
| `database.createLocally needs … engine = "postgres"` | `settings.server.store.engine` is set to `sqlite` somewhere; remove it, `createLocally` sets PostgreSQL |

## Clients

| Symptom | Cause | Fix |
|---|---|---|
| a new client never asks for a login; log: `failed creating connection to Management Service … context deadline exceeded` | the daemon starts with NetBird's cloud address (`api.netbird.io`) and cannot reach it | set the management URL before the first login: `config.ManagementURL` in the NixOS client module, or `netbird up --management-url …` |
| the first ping to a new peer fails, the next ones work | the tunnel is set up with the first packet (lazy connection) | nothing to do |
| connection type is always `Relayed` | UDP 51820 is blocked on a client | allow it in the client's firewall |
| after login: "Waiting for Approval" | *User approval required* is on | approve the user under *Team → Users* |
| login with Keycloak ends with "Internal Server Error", server log `missing "name" claim` | the ID token has no `name` claim | add a mapper in Keycloak (see [operations](operations.md#external-identity-provider)) |
| `NB_AUTH_SECRET` / `NB_STORE_ENCRYPTION_KEY` have no effect | these variables exist since NetBird 0.83 | use `secretFiles` |

## Reverse proxy

| Symptom | Cause | Fix |
|---|---|---|
| the dashboard returns 404 for `/`, but `/index.html` works | `try_files` does not resolve the directory index | `try_files {path} {path}.html {path}index.html {path}/index.html =404` (the Caddy part of the module does this) |
| Caddy log: `obtaining certificate … failed` | ACME cannot reach the host (no public DNS name or ports 80/443 closed) | use your own certificate or `tls internal`, see [getting started](getting-started.md#3-configure-server-dashboard-and-reverse-proxy) |
| proxy on another host: 502 Bad Gateway | the proxy cannot reach port 8080 on the server | on the server, `proxyAddresses` must contain the proxy's address; check with `nc -z <server> 8080` on the proxy |
| gRPC streams are cut at a fixed interval (for example every minute) | read or idle timeout of the proxy; reported for Traefik 3 (60 s by default) | disable the timeout for the NetBird routes |
| the dashboard setup page fails with 403 | `/api/setup` is blocked at the proxy (intended) | create the owner on the server, see [getting started](getting-started.md#4-create-the-owner) |
| all peers show the proxy's address in the dashboard | the server does not trust the proxy's `X-Forwarded-For` | set `proxyAddresses` (or `settings.server.reverseProxy.trustedPeers`) to the proxy's address |
| all peers show the same other address | the proxy itself does not see the client addresses (for example behind a port forward that hides them) | pass the client address to the proxy (NAT forwarding or the PROXY protocol) |

## PostgreSQL (`database.createLocally`)

| Symptom | Cause | Fix |
|---|---|---|
| netbird-server waits or fails after `postgresql-setup.service` failed | PostgreSQL did not start | `journalctl -u postgresql -u postgresql-setup -b` |
| users and peers are gone after switching to PostgreSQL | data is not migrated from SQLite | switch only on a new installation, or migrate the data yourself |

## Health check

`/health` on the health check address reports `unhealthy` on the combined
server, because it counts dedicated relay listeners. Monitor the unit state or
`https://<domain>/oauth2/.well-known/openid-configuration` instead.
