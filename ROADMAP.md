# Roadmap

This is where the module is going. I plan to keep working on it after the
nixpkgs submission; suggestions and help are welcome, just open an issue.

## Next: nixpkgs

- [ ] Agree on maintainers (ideally more than one) and fill in
      `meta.maintainers` in the module and the test
- [ ] Submit the module, the manual chapter and the VM test to nixpkgs
      (`nixos/modules/services/networking/netbird/combined.nix`,
      `nixos/tests/netbird-combined.nix`, release notes entry)
- [ ] Answer [netbirdio/netbird#6910](https://github.com/netbirdio/netbird/discussions/6910)
      and update the NixOS wiki page "Netbird" once the module is merged

## Module

Done in this repository; they will be proposed to nixpkgs as separate changes
after the first submission, to keep that review small.

- [x] **Reverse proxy integration for Caddy** (`caddy.enable`): virtual host
      with the routes the combined server needs (gRPC over h2c, relay
      WebSocket, API, embedded IdP) and the dashboard, on the same host or on a
      separate proxy host (`caddy.backend`)
- [x] **Security headers** in the Caddy part (HSTS, `X-Content-Type-Options`,
      `X-Frame-Options: SAMEORIGIN`, referrer policy, no `Server` header)
- [x] **Owner setup through the proxy**: the VM test checks that Caddy answers
      `/api/setup` with 403
- [x] **Firewall limited to the proxy** (`proxyAddresses`): port 8080 only for
      the reverse proxy, with iptables or nftables
- [x] **Local PostgreSQL** (`database.createLocally`): databases and role,
      socket authentication without a password
- [x] **API token at setup** (`setupPat`), for example for the NetBird Terraform provider
- [x] **Monitoring**: metrics port and a Prometheus example in the manual
- [x] **Admin command** (`netbird-server-admin`): password reset, MFA and
      tokens with the service's configuration

Planned:

- [ ] **nginx** as an alternative to the Caddy part, if there is demand
- [ ] **Login rate limiting** in front of the embedded IdP (for example a
      Caddy rate limit module or fail2ban on the access log); found in the
      OWASP cross-check, see [docs/security-review.md](docs/security-review.md)
- [ ] **Alerting example**: notify when `netbird-server` fails or restarts
      repeatedly (systemd `OnFailure=` or Prometheus rules)
- [ ] **Caddy access log retention and address masking** as options of the
      Caddy part (privacy review T06)
- [ ] **Content-Security-Policy** for the dashboard (the upstream container
      image sets one in its nginx)

## Tests

- [ ] Relayed connection in the VM test (block UDP between the clients and
      check that peers connect through the relay)
- [x] Test with PostgreSQL as the store
- [ ] Run the flake checks on `aarch64-linux`
- [ ] TLS served directly by netbird-server (`settings.server.tls`), which is
      currently not covered

## Upstream (NetBird and nixpkgs)

Behavior of netbird-server that the module works around and that could be
improved upstream. Check for existing issues first.

- [ ] **Default access policy**: let the combined server configuration disable
      the default policy (every new account gets a policy that lets all peers
      reach each other; the management setting `DisableDefaultPolicy` is not
      passed through from the combined configuration)
- [ ] **Empty store key**: fail instead of silently generating a new key, which
      makes existing encrypted data unreadable
- [ ] **Health endpoint**: `/health` reports `unhealthy` on the combined server
      because it counts dedicated relay listeners
- [ ] **Silent drops**: report invalid `reverseProxy` CIDRs and unknown
      configuration fields instead of ignoring them
- [ ] **Client module** (nixpkgs): a fresh client without internet access needs
      `ManagementURL` before its first login, otherwise it keeps dialing
      `api.netbird.io`
- [ ] **Password hashing**: the embedded Dex accepts only bcrypt for local
      users; Argon2id would follow current recommendations (for example BSI
      TR-02102-1)

## Watching

- Multi-factor authentication for local users of the embedded IdP: it can be
  switched on with `netbird-server-admin mfa enable`; watching whether it
  becomes a configuration setting
- Post-quantum key exchange between peers (Rosenpass in the NetBird client)
- New NetBird releases: configuration changes in the combined server

## Out of scope

- Containers (Docker, Podman, Kubernetes): this is a native NixOS module
- The older split setup (management, signal, Coturn): covered by
  `services.netbird.server` in nixpkgs
- NetBird Cloud
