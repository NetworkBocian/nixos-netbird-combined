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
  (NetBird 0.83.2): evaluation checks (21 cases), render script test and a
  VM test with one server and two clients (10 subtests).
- Running in a homelab since 2026-12-05 in an unprivileged Incus (LXC)
  container behind Caddy, with Keycloak as an additional identity provider
  behind the embedded Dex. Restore from backup, start without internet,
  identity provider outage and reboot were tested.
- Not yet submitted to nixpkgs.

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
    openFirewall = true; # 8080/tcp for the reverse proxy, 3478/udp for STUN
    secretFiles = {
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      # base64 of exactly 32 bytes: openssl rand -base64 32
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    settings.server.reverseProxy = {
      trustedHTTPProxies = [ "127.0.0.1/32" ];
      trustedPeers = [ "127.0.0.1/32" ];
    };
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

The full documentation, including a Caddy example, the dashboard and a section
on security and privacy, is in [`modules/combined.md`](modules/combined.md).
It is written as a chapter of the NixOS manual.

## What the module does

- **Secrets stay out of the Nix store.** `secretFiles` are passed with
  `LoadCredential=` and merged into the configuration in `/run/netbird-server`
  (mode 0600) before every start.
- **Fails closed.** Empty secret files, a store key that does not decode to
  32 bytes and a plaintext owner password stop the service. netbird-server
  itself would silently replace an empty store key, which makes encrypted data
  unreadable.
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
  `environment` or a store path in `secretFiles`),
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
nix flake check              # with flakes: all checks below

nix-build tests -A eval      # without flakes: evaluation checks (21 cases)
nix-build tests -A render    # render script, seconds, no VM
nix-build tests -A vm        # server and two clients, needs KVM
```

Without flakes, use `-I nixpkgs=<path or tarball>` to test against another
nixpkgs.

The VM test enrolls two clients (the existing nixpkgs client module) with a
setup key created through the management API, pings in both directions,
restarts the server and checks that the state survives, and checks that an
emptied store key stops the service instead of being replaced.

## Problems this addresses

| Where | Problem | Here |
|---|---|---|
| [netbirdio/netbird#6910](https://github.com/netbirdio/netbird/discussions/6910) | request for NixOS documentation for self-hosting | native module and manual chapter |
| nixpkgs `nixos/tests/netbird.nix` | "TODO: confirm the whole solution is working end-to-end when netbird server is implemented" | VM test with server and clients |
| [NetBird docs: GeoLite in restricted networks](https://docs.netbird.io/selfhosted/maintenance/geo-support) | server without internet access fails to start | offline default |
| [netbirdio/netbird#5335](https://github.com/netbirdio/netbird/issues/5335) | external identity provider in the combined server | documented: add it behind the embedded Dex |
| [NixOS/nixpkgs#499137](https://github.com/NixOS/nixpkgs/issues/499137) | Coturn port entry in the split module | not needed: the combined server has no Coturn |
| this repository | empty store key silently replaced; invalid CIDRs silently dropped | refused at start / at evaluation |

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
