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

## Module: planned options

I want to add these after the first nixpkgs submission. They make common setups
easier and safer; they are left out of the first submission only to keep that
review small, and will follow as separate changes.

- [ ] **Reverse proxy integration**: optional virtual host for Caddy and/or
      nginx with the routes the combined server needs (gRPC over h2c, relay
      WebSocket, API, embedded IdP) and the dashboard, similar to `enableNginx`
      in the existing split module
- [ ] **Firewall limited to the proxy**: an option such as `proxyAddresses`
      that opens port 8080 only for the reverse proxy instead of every source
      (netbird-server binds all addresses, the host part of `listenAddress` is
      ignored)
- [ ] **Local PostgreSQL**: optionally create the database and user
      (`services.postgresql`) when `settings.server.store.engine = "postgres"`,
      using socket authentication so no password is needed
- [ ] **Owner setup through the proxy**: test in the VM that the Caddy example
      really answers `/api/setup` with 403 (today only the configuration is
      checked)
- [ ] **Security headers** for the dashboard and API when the proxy
      integration is used (HSTS, `X-Content-Type-Options`,
      `X-Frame-Options: SAMEORIGIN`, referrer policy)
- [ ] **Monitoring**: document or wire up the metrics port for Prometheus

## Tests

- [ ] Relayed connection in the VM test (block UDP between the clients and
      check that peers connect through the relay)
- [ ] Test with PostgreSQL as the store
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

- Multi-factor authentication for local users of the embedded IdP: whether it
  can be configured declaratively
- Post-quantum key exchange between peers (Rosenpass in the NetBird client)
- New NetBird releases: configuration changes in the combined server

## Out of scope

- Containers (Docker, Podman, Kubernetes): this is a native NixOS module
- The older split setup (management, signal, Coturn): covered by
  `services.netbird.server` in nixpkgs
- NetBird Cloud
