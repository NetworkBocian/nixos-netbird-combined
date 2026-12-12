# nixos-netbird-combined

A NixOS module that runs your own [NetBird](https://netbird.io) server
natively as a systemd service, without containers.

**NetBird** connects computers, servers and phones in a private network based
on WireGuard. The server is the control plane: it manages users and devices,
decides which device may reach which, and helps the devices find each other.
The traffic itself goes directly from device to device, encrypted with
WireGuard; the server's relay only steps in when a direct connection is not
possible.

Since version 0.65, NetBird ships the whole server as one program, the
**combined server** (`netbird-server`): management, signal, relay, STUN and
the login (an embedded Dex). nixpkgs packages it as `netbird-combined` but has
no module for it; the existing `services.netbird.server` covers only the older
setup with separate services and Coturn. This repository provides that module
and is meant to be contributed to nixpkgs.

**What you get**

- the server as one hardened systemd service, secrets kept out of the Nix
  store, safe defaults that fail closed
- optional: Caddy in front with TLS, the dashboard, security headers and the
  owner setup blocked; or a proxy on a separate host with the firewall limited
  to it
- optional: a local PostgreSQL, and `netbird-server-admin` for password resets,
  MFA and tokens
- tests for all of it (evaluation checks and four VM tests, one of them
  following the getting started guide) and a
  [security review](docs/security-review.md) that maps each control to its test

**Start here:** [Getting started](docs/getting-started.md) takes you from an
empty host to two connected devices.

## How it fits together

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 400, "htmlLabels": true}}}%%
flowchart TB
    clients["<b>NetBird clients</b><br/>and browsers"]
    proxy["<b>Reverse proxy</b> · Caddy part<br/>API, IdP, relay, gRPC → server<br/>/api/setup → 403<br/>everything else → dashboard"]
    server["<b>netbird-server</b><br/>management · signal · relay<br/>STUN · login (Dex)"]
    ext["optional: Keycloak or<br/>another OIDC provider"]

    clients -->|"HTTPS, TCP 443"| proxy
    proxy -->|"h2c, TCP 8080"| server
    clients -.->|"STUN, UDP 3478"| server
    server -.-> ext

    classDef actor fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef process fill:#EEEDFE,stroke:#534AB7,color:#26215C
    classDef optional fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C,stroke-dasharray:4 3
    class clients actor
    class proxy,server process
    class ext optional
```

Clients reach the server through the reverse proxy (HTTPS) and send STUN
directly to UDP 3478. Afterwards, peers talk to each other directly over
WireGuard (UDP), or through the relay if a direct connection fails.

| Term | Meaning here |
|---|---|
| combined server | NetBird's single binary `netbird-server`, which replaces the separate management, signal and relay services |
| h2c | HTTP/2 without TLS between the proxy and the server; gRPC needs HTTP/2 |
| Dex | the identity provider built into the combined server; it handles all logins, other providers are added behind it |
| setup key | a key that enrolls a machine without a user login |
| store key | `server.store.encryptionKey`, encrypts personal data in the database; lose it and that data is unreadable |
| PAT | personal access token for the NetBird API |

## Status

- Tested on NixOS 26.11 (NetBird 0.82.0): 77 evaluation checks, the render
  script, the generated Caddy configurations and four VM tests (server with
  two clients, 13 subtests; Caddy on a proxy host with a client, 12; local
  PostgreSQL, 6; the getting started guide, 9). The module without the new
  options (reverse proxy, PostgreSQL, `setupPat`) was also tested against
  nixpkgs master `2f1f930b` (NetBird 0.83.2).
- Running in a homelab since 2026-12-05 in an unprivileged Incus (LXC)
  container behind Caddy, with Keycloak as an additional identity provider
  behind the embedded Dex. Restore from backup, start without internet,
  identity provider outage and reboot were tested.
- Not yet submitted to nixpkgs. Plans and ideas: [ROADMAP.md](ROADMAP.md).

## Documentation

| Document | Content |
|---|---|
| [Getting started](docs/getting-started.md) | from an empty host to two connected peers, with a check after each step |
| [Examples](examples/) | [server, dashboard and Caddy on one host](examples/caddy.nix), [Caddy on a separate proxy host](examples/proxy-host.nix) (both checked by the tests) |
| [Manual chapter](modules/combined.md) | options, reverse proxy, secrets, PostgreSQL, monitoring, GeoLite, backups, security and privacy |
| [Operations](docs/operations.md) | backups, restore, updates, rotating secrets, external identity provider, emergency login |
| [Troubleshooting](docs/troubleshooting.md) | error messages and their causes |
| [Privacy review](docs/privacy-review.md) | LINDDUN PRO: data flow diagram, which personal data is stored where, privacy threats and measures |
| [Security review](docs/security-review.md) | threats, controls and the test that proves each one; what is logged where |
| [Changelog](CHANGELOG.md) | what changed in each release |
| [Roadmap](ROADMAP.md) | what is planned |
| [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) | how to help, how to report vulnerabilities |

## Requirements

- NixOS with the `netbird-combined` package; tested with NixOS 26.11 and
  nixpkgs master, older releases are untested.
- A reverse proxy that terminates TLS on port 443 and forwards to port 8080
  (gRPC over h2c, WebSocket for the relay). The module can set up Caddy for
  you (`caddy.enable`), on the same host or on a separate proxy host.
- The secret files on the host, for example from
  [sops-nix](https://github.com/Mic92/sops-nix) or
  [agenix](https://github.com/ryantm/agenix).

## Usage

### Without flakes

```nix
{ ... }:
let
  # pin a release and its hash; replace <hash>. Get the hash with
  #   nix-prefetch-url --unpack https://github.com/NetworkBocian/nixos-netbird-combined/archive/refs/tags/v0.1.2.tar.gz
  # With the hash Nix checks the download and does not fetch it again.
  netbirdCombined = builtins.fetchTarball {
    url = "https://github.com/NetworkBocian/nixos-netbird-combined/archive/refs/tags/v0.1.2.tar.gz";
    sha256 = "<hash>";
  };
in
{
  imports = [ "${netbirdCombined}/modules/combined.nix" ];

  services.netbird.combined = {
    enable = true;
    domain = "netbird.example.com";
    openFirewall = true; # 3478/udp for STUN; 8080/tcp only for proxyAddresses
    secretFiles = {
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      # base64 of exactly 32 bytes: openssl rand -base64 32
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    # reverse proxy on another host: port 8080 is opened for it only, and its
    # X-Forwarded-For is trusted (the default trusts only localhost)
    proxyAddresses = [ "10.0.0.2/32" ];
  };
}
```

### With flakes

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    netbird-combined = {
      url = "github:NetworkBocian/nixos-netbird-combined";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, netbird-combined, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        netbird-combined.nixosModules.default
        ./configuration.nix # services.netbird.combined = { ... } as above
      ];
    };
  };
}
```

A complete, tested example with the dashboard and Caddy on one host is in
[`examples/caddy.nix`](examples/caddy.nix), one with Caddy on a separate proxy
host in [`examples/proxy-host.nix`](examples/proxy-host.nix).

The full documentation, including the reverse proxy, the dashboard, how to
create the secrets, PostgreSQL, monitoring, backups and a section on security
and privacy, is in [`modules/combined.md`](modules/combined.md). It is written
as a chapter of the NixOS manual.

### Options

| Option | Default | Purpose |
|---|---|---|
| `enable` | `false` | run `netbird-server` |
| `package` | `pkgs.netbird-combined` | package to use |
| `domain` | `null` | public domain behind the reverse proxy; sets defaults for the exposed address, the issuer and the dashboard redirect URIs |
| `settings` | `{ }` (plus safe defaults, e.g. GeoLite updates off) | the server's `config.yaml` as a Nix attribute set (no secrets, it is written to the Nix store) |
| `secretFiles` | `{ }` | configuration path → secret file, merged in at start (e.g. `"server.authSecret"`) |
| `environmentFile` | `null` | file with secret `NB_*` variables |
| `environment` | `{ }` | non-secret `NB_*` variables |
| `openFirewall` | `false` | with `caddy.enable`: 80/443 tcp (also on a proxy-only host); where the server runs: 3478/udp, and without Caddy 8080/tcp (only for `proxyAddresses` if set) |
| `proxyAddresses` | `[ ]` | reverse proxy on another host: open 8080/tcp for these addresses only and trust their `X-Forwarded-For` |
| `caddy.enable` | `false` | Caddy virtual host with all routes, the dashboard, security headers and `/api/setup` blocked |
| `caddy.backend` | `null` (local server) | address of netbird-server when Caddy runs on a separate proxy host, e.g. `"10.0.0.3:8080"` (see [`examples/proxy-host.nix`](examples/proxy-host.nix)) |
| `database.createLocally` | `false` | local PostgreSQL for the stores, peer authentication without a password |
| `setupPat` | `false` | the owner setup returns an API token, e.g. for the NetBird Terraform provider |
| `adminCommand` | `true` | install `netbird-server-admin`: password reset, MFA, tokens with the service's configuration |

All options are under `services.netbird.combined`.

## What the module does

- **Secrets stay out of the Nix store.** `secretFiles` are passed with
  `LoadCredential=` and merged into the configuration in `/run/netbird-server`
  (mode 0600) before every start.
- **Fails closed.** Empty secret files, a store key that does not decode to
  32 bytes and a plaintext owner password stop the service. netbird-server
  itself would silently replace an empty store key, which makes encrypted data
  unreadable.
- **Safe defaults for the reverse proxy.** Only localhost may set
  `X-Forwarded-For` unless `proxyAddresses` or
  `settings.server.reverseProxy.trustedPeers` say otherwise (netbird-server
  alone trusts every source). The Caddy part blocks the owner setup
  (`/api/setup`), which is open until an owner exists, and sends security
  headers. `proxyAddresses` opens port 8080 for the proxy only.
- **Rejects mistakes at evaluation time:** secrets in `settings` or
  `environment`, DSNs with passwords, `reverseProxy` entries that are not CIDRs
  (netbird-server drops them silently), malformed `secretFiles` keys. Warns
  about an empty `trustedPeers`, debug logging and unknown `secretFiles` keys.
- **Starts without internet.** `settings.server.disableGeoliteUpdate` defaults
  to `true` (upstream: `false`, which makes the server exit at startup when the
  GeoLite download site is unreachable).
- **Hardened unit:** `DynamicUser`, `PrivateUsers`, no capabilities,
  system call filter and more; `systemd-analyze security` reports 1.2.

## Security

The module was reviewed with
[STRIDE](https://learn.microsoft.com/azure/security/develop/threat-modeling-tool-threats)
(threats at the boundary Nix evaluation → render script → service) and
[LINDDUN](https://linddun.org/) PRO (personal data, with a data flow diagram,
see [docs/privacy-review.md](docs/privacy-review.md)). The findings
were fixed in the module and are covered by tests:

- secrets cannot end up in the world-readable Nix store (through `settings`,
  `environment`, or a store path in `secretFiles` or `environmentFile`),
- secrets with special characters cannot inject anything into the rendered
  configuration,
- the service refuses to start with empty or malformed secrets instead of
  falling back to insecure or data-destroying defaults,
- the systemd unit runs without root, capabilities or a shared user namespace,
  and a VM test keeps its `systemd-analyze security` level at or below 2.0.

With the Caddy part and `proxyAddresses`, the module also blocks the owner
setup, sends security headers and limits port 8080 to the proxy. What stays
with the administrator (the `Default` access policy, backups of the store key,
multi-factor authentication, settings of a proxy other than Caddy) is listed in
the section *Security and privacy considerations* of
[`modules/combined.md`](modules/combined.md). One known deviation: the embedded
Dex requires a bcrypt hash for the local owner password, while
[BSI TR-02102-1](https://www.bsi.bund.de/dok/TR-02102-en) recommends Argon2id; prefer an external identity provider with MFA for daily
use.

Every threat, its control and the test that verifies it, plus what is logged
where, are listed in [docs/security-review.md](docs/security-review.md).

This is a technical review, not a certification. The module can support
controls of frameworks such as ISO/IEC 27001/27002, BSI IT-Grundschutz or NIS2
(for example secret handling, hardening, logging), but compliance is a property
of an organization and its processes, not of a module.

To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Tests

```sh
bash tests/run.sh            # all checks with a summary (needs flakes; VM tests need KVM)
nix flake check              # the same without the summary and the format check

nix-build tests -A eval      # without flakes: evaluation checks (77 cases, incl. both examples)
nix-build tests -A render    # render script, seconds, no VM
nix-build tests -A caddy     # generated Caddy configurations (caddy adapt)
nix-build tests -A vm        # server and two clients, needs KVM
nix-build tests -A vm-proxy     # server, Caddy proxy host and a client
nix-build tests -A vm-postgres  # server with a local PostgreSQL
nix-build tests -A vm-guide     # the getting started guide, local setup without a domain
```

Without flakes, use `-I nixpkgs=<path or tarball>` to test against another
nixpkgs.

- `vm` enrolls two clients (the existing nixpkgs client module) with a setup
  key created through the management API, pings in both directions, restarts
  the server and checks that the state survives, and checks that an emptied
  store key stops the service instead of being replaced.
- `vm-proxy` puts Caddy on a separate host with a test CA and checks that a
  client joins through it, that `/api/setup` is blocked, the security headers,
  the dashboard, the redirect from HTTP to HTTPS, that a forged
  `X-Forwarded-For` does not reach the server, and that port 8080 is reachable
  from the proxy only.
- `vm-postgres` checks the databases, their owner, that no SQLite files are
  used and that the data survives a restart.
- `vm-guide` follows [getting started](docs/getting-started.md) with the
  local setup (`netbird.home.arpa`, `tls internal`): it runs the guide's
  commands as they are written there (secrets, store key check, server checks,
  checks from outside, owner with a password full of special characters, the
  setup key file), and two clients join and ping each other. The evaluation
  fails if one of these commands is changed in the guide but not in the test.

## Problems this addresses

| Where | Problem | Here |
|---|---|---|
| [netbirdio/netbird#6910](https://github.com/netbirdio/netbird/discussions/6910) | request for NixOS documentation for self-hosting | native module and manual chapter |
| nixpkgs `nixos/tests/netbird.nix` | "TODO: confirm the whole solution is working end-to-end when netbird server is implemented" | VM test with server and clients |
| [NetBird docs: GeoLite in restricted networks](https://docs.netbird.io/selfhosted/maintenance/geo-support) | server without internet access fails to start | offline default |
| [netbirdio/netbird#5335](https://github.com/netbirdio/netbird/issues/5335) | external identity provider in the combined server | documented: add it behind the embedded Dex |
| this repository | empty store key silently replaced; invalid CIDRs silently dropped | refused at start / at evaluation |

## Further reading

| Topic | Link |
|---|---|
| NetBird self-hosting and the configuration file | <https://docs.netbird.io/selfhosted/maintenance/configuration-files> |
| NetBird source code (`combined/` is the combined server) | <https://github.com/netbirdio/netbird> |
| NetBird Terraform provider (manage groups and policies as code) | <https://github.com/netbirdio/terraform-provider-netbird> |
| Dex, the embedded identity provider | <https://dexidp.io/> |
| Caddyfile reference | <https://caddyserver.com/docs/caddyfile> |
| systemd sandboxing and `LoadCredential=` | <https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html> |
| NixOS VM tests | <https://nixos.org/manual/nixos/stable/#sec-nixos-tests> |
| nixpkgs automation/AI policy | <https://github.com/NixOS/nixpkgs/blob/master/CONTRIBUTING.md#automationai-policy> |

## Contributing

Issues and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

The approach of passing secrets with `LoadCredential=` and merging them into
the configuration with `jq`, the admin command, the local PostgreSQL setup and
a few lines are adapted from
[tioan/nixos-netbird-server](https://github.com/tioan/nixos-netbird-server)
(MIT). Its scope is broader (Traefik, NetBird's reverse proxy, the debug
bundle upload server); this module focuses on the combined server and its
tests.

## Use of AI

Most of the code, the tests and the documentation were drafted with an AI
coding assistant (Claude by Anthropic). I defined the requirements, made the
design decisions, reviewed the changes and tested everything myself: on
NixOS 26.11, against nixpkgs master and in daily use in my own homelab. I am
responsible for this code; questions, reviews and corrections are welcome.

## License

MIT, see [LICENSE](LICENSE). The NetBird server itself (`netbird-combined`)
is licensed under AGPL-3.0-only.
