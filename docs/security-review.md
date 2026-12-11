# Security review

What was checked, what the module does about it, and which test proves it.
Two reviews so far:

| Date | Scope | Method |
|---|---|---|
| 2026-12-06 | the module core: Nix evaluation → render script → service | [STRIDE](https://learn.microsoft.com/azure/security/develop/threat-modeling-tool-threats) for threats, LINDDUN categories as a checklist for personal data |
| 2026-12-11 | personal data | [LINDDUN](https://linddun.org/) PRO with a data flow diagram, see [privacy-review.md](privacy-review.md) |
| 2026-12-08 | the options added since: Caddy part, `proxyAddresses`, local PostgreSQL, `setupPat`, `netbird-server-admin`; logging | the same |

This is a technical review of the module, not an audit of NetBird itself and
not a certification.

## Run the checks yourself

```shell
bash tests/run.sh                                  # all tests, summary at the end
systemd-analyze security netbird-server            # on a running server; expected: about 1.2
journalctl -t netbird-server-admin                 # who ran which admin subcommand
```

The test names below refer to `tests/eval.nix` (evaluation, seconds) and the
VM tests `vm`, `vm-proxy` and `vm-postgres` (subtest names in quotes).

## Threats and controls

### Secrets (Information disclosure, Tampering)

| Threat | Control | Verified by |
|---|---|---|
| a secret ends up in the world-readable Nix store | secrets only through `secretFiles` (`LoadCredential=`) or `environmentFile`; secrets in `settings`, `environment`, DSNs with a password (`password=`, also with spaces around `=`, or `user:password@` in a URL) and store paths are rejected at evaluation | eval: `secretInSettings`, `secretInEnvironment`, `dsnWithPassword…`, `dsnWithSpacedPassword`, `storePathIn…Rejected` |
| a secret with special characters changes the configuration | `jq --rawfile`, keys restricted to identifiers | render test `special`; eval: `invalidSecretPath` |
| an empty store key makes netbird-server generate a new one, existing data becomes unreadable | the render script refuses empty files and store keys that are not 32 bytes; the store key is always required in `secretFiles`, also with NetBird >= 0.83, where a `NB_STORE_ENCRYPTION_KEY` missing from `environmentFile` would go unnoticed | render tests; eval: `noStoreKey`, `storeKeyNotFromEnvironment`; vm: "an empty store key is refused instead of replaced (fail closed)" |
| the rendered configuration is readable by others | `/run/netbird-server`, mode 0700/0600, removed on stop | vm: "secrets are merged into the runtime config only" |
| secrets in the logs | no secret is logged by the module; debug logging (which prints the start of `NB_*` secrets) causes a warning | vm: "logs: no secrets in the journal, …" (store key, relay secret, API token, both passwords) |
| the admin command leaks a password through its arguments | fixed unit description (the arguments do not reach the journal); documentation recommends `--password-file -` | vm: same subtest |

### Reverse proxy and network (Spoofing, Elevation of privilege)

| Threat | Control | Verified by |
|---|---|---|
| anyone creates the owner account before the administrator (`/api/setup` is open until an owner exists) | the Caddy part answers `/api/setup` with 403; the owner is created on the server itself | caddy test (route order); vm-proxy: "owner setup is blocked at the proxy" |
| a client fakes its address with `X-Forwarded-For` | only `trustedPeers` may set it; default localhost, or `proxyAddresses`; entries that are not valid CIDRs (missing prefix, octet > 255, prefix > 32/128, leading zeros, malformed IPv6) are rejected, because netbird-server drops them silently and an all-invalid list would trust everyone; `/0` entries and an empty list warn | eval: `cidrWithoutMask`, `cidrInvalidEntries`, `cidrValidEntries`, `proxyAddressesInvalid`, `emptyTrustedPeersWarns`, `defaultRouteWarns`; vm-proxy: diagnostic `connection_ip` is the client's address |
| port 8080 (plain HTTP, gRPC) reachable from everywhere | closed by default; `proxyAddresses` opens it for the proxy only (iptables or nftables) | eval: `proxyAddressesIptables`, `proxyAddressesNftables`; vm-proxy: "port 8080 is open for the proxy only" |
| clickjacking, MIME sniffing, downgrade to HTTP | security headers in the Caddy part (HSTS, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`), `Server` header removed | vm-proxy: "dashboard and security headers" |
| metrics and the legacy gRPC port reachable | not opened in the firewall | vm: "metrics endpoint", "ports and firewall" |
| `openFirewall` opens 8080 to everyone, so clients bypass the proxy (and `/api/setup`) | with the Caddy part, `openFirewall` opens 80/443 instead of 8080; without Caddy and `proxyAddresses`, a warning | eval: `openFirewallWithCaddyKeeps8080Closed`, `openFirewallWithoutProxyWarns`, `exampleKeeps8080Closed`, `openFirewallOnProxyHost` |
| a secret file is read differently by the checks and by netbird-server (Windows line endings, trailing spaces, spaces inside the store key) | the checks run on the value exactly as it is rendered (only trailing LF/CRLF removed): the owner password must be exactly one bcrypt hash, the store key exactly 43 base64 characters and `=` (what `base64.StdEncoding` accepts for 32 bytes; `base64 -d` would accept trailing garbage and missing padding) | render tests `crlf`, `twolines`, `trailing`, `keyspace`, `keygarbage`, `keynopad` |
| the NixOS firewall is disabled, so `openFirewall` and `proxyAddresses` protect nothing | warning at evaluation | eval: `firewallDisabledWarns`, `firewallDisabledWithoutFirewallOptionsQuiet` |
| a client forges `X-Forwarded-For` through the proxy | Caddy replaces it with the client's address (no trusted proxies in front of Caddy) | vm-proxy: "a forged X-Forwarded-For from the client does not reach the server" |
| login and API over plain HTTP | Caddy redirects HTTP to HTTPS | vm-proxy: "plain HTTP is redirected to HTTPS" |

### Service and host (Elevation of privilege, Tampering)

| Threat | Control | Verified by |
|---|---|---|
| a compromised netbird-server takes over the host | `DynamicUser` (static user only with a local PostgreSQL), no capabilities, own user namespace, system call filter, read-only system | vm: "server starts hardened" (`systemd-analyze security` ≤ 2.0) |
| the admin command runs with more rights than the service | runs in a transient unit with the same user and the same sandboxing; root only | vm: "admin command (netbird-server-admin)" |
| another local user reads or changes the database | SQLite in a 0700 state directory; PostgreSQL with peer authentication, databases owned by the service user, no password | vm-postgres: "databases belong to the service user" |
| a database name breaks out of the SQL statement or the DSN (`database.names.*` end up in `ALTER DATABASE "<name>"` and in `dbname=<name>`) | the option type allows plain identifiers only (letters, digits, `_`, `-`) | eval: `dbNameWithQuoteRejected`, `dbNameWithSpaceRejected`, `dbNameCustomAccepted` |

### Personal data (LINDDUN)

The full analysis with data flow diagram, data inventory and 14 threats is in
[privacy-review.md](privacy-review.md). Summary:

| Data | Where | Note |
|---|---|---|
| user e-mail addresses and names | database, encrypted with the store key | lost store key = lost data; keep it with the backups |
| peer names, IP addresses, operating systems, login times, activity log | database | in every backup; plan retention and access |
| client IP addresses, request paths, user agents | Caddy access log `/var/log/caddy/access-<domain>.log` | the `Authorization` header (API token) is not logged in clear text (vm-proxy: "logs: Caddy access log without credentials"); Caddy rotates the file, retention via `roll_keep`/`roll_keep_for` in `services.caddy.virtualHosts.<name>.logFormat` |
| anonymous usage statistics | would go to `metrics.netbird.io` | off by default in the module (eval: `anonymousMetricsOffByDefault`) |

## Mapping to OWASP Top 10:2025 and CWE Top 25

The [OWASP Top 10:2025](https://owasp.org/Top10/2025/) is an awareness list
for web applications, not a checklist; the
[CWE Top 25](https://cwe.mitre.org/top25/) ranks weakness types behind
published vulnerabilities. Both were used as a cross-check of the review
above. Only the categories that apply to a NixOS module are listed.

| OWASP Top 10:2025 | Here | Status |
|---|---|---|
| A01 Broken Access Control | `/api/setup`, port 8080, admin command | covered (see the tables above) |
| A02 Security Misconfiguration | `trustedPeers`, firewall, headers, debug logging | covered: safe defaults, assertions, warnings |
| A03 Software Supply Chain Failures | nixpkgs, NetBird and dashboard versions | partly: `flake.lock` pins nixpkgs; no notification about NetBird security releases |
| Cryptographic Failures | store key, owner password hash | covered; bcrypt instead of Argon2id is a known deviation (Dex) |
| Injection | render script, admin command arguments | covered: `jq --rawfile`, identifier-only keys, render test `special` |
| Insecure Design | netbird-server replacing an empty store key | covered: the service refuses to start |
| Authentication Failures | local login, MFA | **gap**: no limit on login attempts; MFA available, not enforced |
| Software or Data Integrity Failures | configuration and secrets | covered: no store paths for secrets, configuration rendered at every start |
| Logging & Alerting Failures | logs | logging covered and tested; **gap**: no alerting |
| A10 Mishandling of Exceptional Conditions | errors in scripts and at start | covered: `set -euo pipefail`, fail closed on bad secrets |

| CWE Top 25 (relevant entries) | Here |
|---|---|
| OS command injection | render script and admin command: no `eval`, values only through `jq --rawfile` and quoted arguments |
| missing authorization / authentication | `/api/setup` blocked, admin command root only |
| improper access control | port 8080 limited, 0700 directories, database owned by the service user |
| memory safety (buffer overflows, use after free and similar) | not applicable to the module (Nix and shell); NetBird is written in Go and reviewed upstream |

## Logs: what is written where

| Source | Where | Contains |
|---|---|---|
| netbird-server | `journalctl -u netbird-server` | start, configuration summary without secrets, errors, peer connections |
| netbird-server-admin | `journalctl -t netbird-server-admin` | `run by <user>: <subcommand>` (only plain words, never options or values) |
| NetBird activity log | dashboard, *Activity* | user and admin actions inside NetBird; according to the NetBird sources, `netbird-server admin` records its changes there too and prints a warning if it cannot |
| Caddy | `/var/log/caddy/access-<domain>.log` (JSON) | every request through the proxy |
| render script | `journalctl -u netbird-server` | why the service refused to start (empty secret, wrong key format, plaintext password) |

## Left to the administrator

- The `Default` access policy (all peers reach each other): restrict or replace
  it in the dashboard.
- Multi-factor authentication: `netbird-server-admin mfa enable` for local
  users, or an external identity provider with MFA.
- Brute force against the login: neither the module nor Caddy limits the rate
  of login attempts. MFA and an identity provider with a lockout reduce the
  risk.
- Alerting: nothing notifies you when the service fails or logins look
  suspicious; connect the journal or the metrics to your monitoring.
- Backups of the state and the store key, and their protection.
- Retention of the Caddy access log and the activity log.
- Settings of a reverse proxy other than the Caddy part.
- The owner password is a bcrypt hash (required by Dex);
  [BSI TR-02102-1](https://www.bsi.bund.de/dok/TR-02102-en) recommends Argon2id.

## Not covered

- TLS served directly by netbird-server (`settings.server.tls`).
- The NetBird client and the security of NetBird's own code.
- `aarch64-linux` (untested).
