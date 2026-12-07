# nixos-netbird-combined

A NixOS module for NetBird's **combined server** (`netbird-server` from the
nixpkgs package `netbird-combined`): management, signal, relay, STUN and the
embedded identity provider (Dex) in one systemd service, without containers.

nixpkgs packages the combined server but has no module for it; the existing
`services.netbird.server` covers only the older split setup (management,
signal, Coturn). The goal of this repository is a module that can be
contributed to nixpkgs.

## Status

- Tested on NixOS 26.11 (NetBird 0.82.0) and nixpkgs master `2f1f930b`
  (NetBird 0.83.2): evaluation checks, render script test and a
  VM test with one server and two clients (10 subtests).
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
| [Roadmap](ROADMAP.md) | what is planned |
| [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) | how to help, how to report vulnerabilities |

## Requirements

- NixOS with the `netbird-combined` package; tested with NixOS 26.11 and
  nixpkgs master, older releases are untested.
- A reverse proxy that terminates TLS on port 443 and forwards to port 8080
  (gRPC over h2c, WebSocket for the relay). The module can set up Caddy for
  you (`caddy.enable`), on the same host or on a separate proxy host.
- The secret files on the host, for example from sops-nix or agenix.

## Usage

### Without flakes

```nix
{ ... }:
let
  # pin a commit; replace <commit> with a real one
  netbirdCombined = builtins.fetchTarball
    "https://github.com/NetworkBocian/nixos-netbird-combined/archive/<commit>.tar.gz";
in
{
  imports = [ "${netbirdCombined}/modules/combined.nix" ];

  services.netbird.combined = {
    enable = true;
    domain = "netbird.example.com";
    openFirewall = true; # 8080/tcp for a proxy on another host, 3478/udp for STUN
    secretFiles = {
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      # base64 of exactly 32 bytes: openssl rand -base64 32
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    # address of your reverse proxy; the default trusts only localhost
    settings.server.reverseProxy.trustedPeers = [ "10.0.0.2/32" ];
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

| Option | Purpose |
|---|---|
| `enable` | run `netbird-server` |
| `package` | package to use (default: `pkgs.netbird-combined`) |
| `domain` | public domain behind the reverse proxy; sets defaults for the exposed address, the issuer and the dashboard redirect URIs |
| `settings` | the server's `config.yaml` as a Nix attribute set (no secrets, it is written to the Nix store) |
| `secretFiles` | configuration path → secret file, merged in at start (e.g. `"server.authSecret"`) |
| `environmentFile` | file with secret `NB_*` variables |
| `environment` | non-secret `NB_*` variables |
| `openFirewall` | open 8080/tcp (reverse proxy) and 3478/udp (STUN) |
| `proxyAddresses` | reverse proxy on another host: open 8080/tcp for these addresses only and trust their `X-Forwarded-For` |
| `caddy.enable` | Caddy virtual host with all routes, the dashboard, security headers and `/api/setup` blocked; `caddy.backend` for a separate proxy host |
| `database.createLocally` | local PostgreSQL for the stores, peer authentication without a password |
| `setupPat` | the owner setup returns an API token, e.g. for Terraform or OpenTofu |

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

The module was reviewed with STRIDE (threats at the boundary Nix evaluation →
render script → service) and a short LINDDUN pass (personal data). The findings
were fixed in the module and are covered by tests:

- secrets cannot end up in the world-readable Nix store (through `settings`,
  `environment`, or a store path in `secretFiles` or `environmentFile`),
- secrets with special characters cannot inject anything into the rendered
  configuration,
- the service refuses to start with empty or malformed secrets instead of
  falling back to insecure or data-destroying defaults,
- the systemd unit runs without root, capabilities or a shared user namespace,
  and a VM test keeps its `systemd-analyze security` level at or below 2.0.

What the module cannot enforce (reverse proxy settings, firewall, the `Default`
access policy, backups of the store key, multi-factor authentication) is listed
in the section *Security and privacy considerations* of
[`modules/combined.md`](modules/combined.md). One known deviation: the embedded
Dex requires a bcrypt hash for the local owner password, while BSI TR-02102-1
recommends Argon2id; prefer an external identity provider with MFA for daily
use.

This is a technical review, not a certification. The module can support
controls of frameworks such as ISO/IEC 27001/27002, BSI IT-Grundschutz or NIS2
(for example secret handling, hardening, logging), but compliance is a property
of an organisation and its processes, not of a module.

To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Tests

```sh
bash tests/run.sh            # all checks with a summary (needs flakes; VM tests need KVM)
nix flake check              # the same without the summary and the format check

nix-build tests -A eval      # without flakes: evaluation checks (51 cases, incl. both examples)
nix-build tests -A render    # render script, seconds, no VM
nix-build tests -A caddy     # generated Caddy configurations (caddy adapt)
nix-build tests -A vm        # server and two clients, needs KVM
nix-build tests -A vm-proxy     # server, Caddy proxy host and a client
nix-build tests -A vm-postgres  # server with a local PostgreSQL
```

Without flakes, use `-I nixpkgs=<path or tarball>` to test against another
nixpkgs.

- `vm` enrolls two clients (the existing nixpkgs client module) with a setup
  key created through the management API, pings in both directions, restarts
  the server and checks that the state survives, and checks that an emptied
  store key stops the service instead of being replaced.
- `vm-proxy` puts Caddy on a separate host with a test CA and checks that a
  client joins through it, that `/api/setup` is blocked, the security headers,
  the dashboard, and that port 8080 is reachable from the proxy only.
- `vm-postgres` checks the databases, their owner, that no SQLite files are
  used and that the data survives a restart.

## Problems this addresses

| Where | Problem | Here |
|---|---|---|
| [netbirdio/netbird#6910](https://github.com/netbirdio/netbird/discussions/6910) | request for NixOS documentation for self-hosting | native module and manual chapter |
| nixpkgs `nixos/tests/netbird.nix` | "TODO: confirm the whole solution is working end-to-end when netbird server is implemented" | VM test with server and clients |
| [NetBird docs: GeoLite in restricted networks](https://docs.netbird.io/selfhosted/maintenance/geo-support) | server without internet access fails to start | offline default |
| [netbirdio/netbird#5335](https://github.com/netbirdio/netbird/issues/5335) | external identity provider in the combined server | documented: add it behind the embedded Dex |
| this repository | empty store key silently replaced; invalid CIDRs silently dropped | refused at start / at evaluation |

## Contributing

Issues and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

The approach of passing secrets with `LoadCredential=` and merging them into
the configuration with `jq`, and a few lines, are adapted from
[tioan/nixos-netbird-server](https://github.com/tioan/nixos-netbird-server)
(MIT). Its scope is broader (Traefik, reverse proxy, upload server); this
module focuses on the combined server and its tests.

## Use of AI

Most of the code, the tests and the documentation were drafted with an AI
coding assistant (Claude by Anthropic). I defined the requirements, made the
design decisions, reviewed the changes and tested everything myself: on
NixOS 26.11, against nixpkgs master and in daily use in my own homelab. I am
responsible for this code; questions, reviews and corrections are welcome.

## License

MIT, see [LICENSE](LICENSE). The NetBird server itself (`netbird-combined`)
is licensed under AGPL-3.0-only.
