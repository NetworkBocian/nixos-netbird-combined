# Changelog

Notable changes of the module `services.netbird.combined`. Versions are git
tags; the module follows the `netbird-combined` package of the NixOS channel
it is tested on (NixOS 26.11, NetBird 0.82.0).

## Unreleased

### Documentation

- `docs/getting-started.md` rewritten: 13 steps, each with the reason, commands
  to copy, the expected output and what to do if it differs; prerequisite
  checks, owner setup with `jq` (passwords with any characters), setup key
  without echo, connection types, backups and a table of common problems.
- Local setup without a domain (`netbird.home.arpa`, `tls internal`, trusting
  Caddy's CA) in step 2.

### Tests

- New VM test `vm-guide`: runs the commands of the getting started guide as
  they are written there, with the local setup; the evaluation fails if the
  guide and the test drift apart.

## v0.1.2 (2026-12-12)

### Changed

- The store key is always required in `secretFiles`, also with NetBird >= 0.83.
  Before, an `environmentFile` was accepted instead, so a missing
  `NB_STORE_ENCRYPTION_KEY` would have let netbird-server generate a new key.
- The secret checks of the render script look at the value exactly as it is
  rendered (only trailing LF/CRLF removed):
  - the owner password with trailing spaces is refused
  - the store key must be exactly 43 base64 characters and `=`; spaces,
    trailing garbage and missing padding are refused (netbird-server decodes
    it with `base64.StdEncoding`)
- `openFirewall` with `caddy.enable` also opens 80/443 on a proxy host that
  does not run the server.
- `settings.server.listenAddress` must use a port from 1 to 65535.
- A PostgreSQL DSN with `password = …` (spaces around `=`, accepted by libpq
  and pgx) is rejected like `password=…`; before, it ended up in the Nix store
  without an error.

### Documentation and tests

- README pins the release tag in the non-flake example.
- The render test prints one line per case; `tests/run.sh` shows the count.
- New checks: `trailing`, `keyspace`, `keygarbage`, `keynopad` (render);
  `openFirewallOnProxyHost`, `listenPortZero`, `listenPortTooHigh`,
  `storeKeyNotFromEnvironment`, `dsnWithSpacedPassword`,
  `dsnWithoutPasswordAllowed` (eval).

## v0.1.1 (2026-12-11)

- `settings.server.disableAnonymousMetrics` defaults to `true`: no usage
  statistics to `metrics.netbird.io` unless enabled.
- Privacy review with LINDDUN PRO and a data flow diagram
  ([docs/privacy-review.md](docs/privacy-review.md)).
- Diagrams in README and docs easier to read.

## v0.1.0 (2026-12-11)

First release: the module for NetBird's combined server (management, signal,
relay, STUN, embedded IdP in one process) with

- secrets through `secretFiles` (`LoadCredential=`), checked before every start
- systemd hardening, dynamic user
- optional Caddy virtual host, also on a separate proxy host, with the dashboard
- `proxyAddresses` for a reverse proxy on another host, `openFirewall`
- local PostgreSQL (`database.createLocally`)
- `netbird-server-admin`, `setupPat`
- evaluation, render, Caddy and VM tests; security review
