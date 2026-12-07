# Getting started

From an empty host to two connected peers. Each step ends with a check, so you
know it worked before you continue. Names and addresses are examples; replace
`netbird.example.com` with your own domain.

Tested with NixOS 26.11 and NetBird 0.82. Commands run as root on the server
unless stated otherwise.

## 1. Before you start

- A DNS name (here `netbird.example.com`) that points to the server.
- Reachable from the clients: TCP 443 (and 80 for ACME), UDP 3478 (STUN).
- The module imported, see [README](../README.md#usage).

## 2. Create the three secrets

| Secret | Format | What it protects | If it is lost or changed |
|---|---|---|---|
| `server.authSecret` | any string | signs the relay credentials | peers fetch new ones, harmless |
| `server.store.encryptionKey` | base64 of exactly 32 bytes | encrypted database fields (user e-mail addresses and names, invitations) | **those fields become unreadable**; back it up with the data |
| `server.auth.sessionCookieEncryptionKey` | base64 of 16, 24 or 32 bytes | dashboard login cookies | everyone has to log in again |

With a secret manager (recommended), for example sops-nix:

```nix
sops.secrets."netbird/auth-secret" = { };
sops.secrets."netbird/store-key" = { };
sops.secrets."netbird/cookie-key" = { };
# in services.netbird.combined:
secretFiles = {
  "server.authSecret" = config.sops.secrets."netbird/auth-secret".path;
  "server.store.encryptionKey" = config.sops.secrets."netbird/store-key".path;
  "server.auth.sessionCookieEncryptionKey" = config.sops.secrets."netbird/cookie-key".path;
};
```

The values come from `openssl rand -base64 32`, one per secret.

Without a secret manager, create root-only files that survive a reboot:

```shell
umask 077
mkdir -p /var/lib/netbird-secrets
for f in auth-secret store-key cookie-key; do
  openssl rand -base64 32 > /var/lib/netbird-secrets/$f
done
ls -l /var/lib/netbird-secrets   # expected: three files, -rw------- root root
```

The module refuses to start if a file is empty or the store key does not
decode to 32 bytes.

## 3. Configure server, dashboard and reverse proxy

Copy [`examples/caddy.nix`](../examples/caddy.nix) into your configuration,
set your domain and the secret paths, and rebuild. `caddy.enable = true` sets
up Caddy with all routes, the dashboard, security headers and the blocked
owner setup; Caddy gets its certificate through ACME. Without a public DNS name,
add your own certificate (`tls <cert> <key>` in
`services.caddy.virtualHosts.<domain>.extraConfig`) or Caddy's internal CA
(`tls internal`).

If Caddy runs on another host, use
[`examples/proxy-host.nix`](../examples/proxy-host.nix) there and set
`proxyAddresses` on the server (see the comments in that file).

```shell
nixos-rebuild switch
systemctl is-active netbird-server caddy
# expected: active, active
journalctl -u netbird-server -b --no-pager | grep -E ' (ERRO|FATL) '
# expected: no output
```

Check from any machine that the server answers through the proxy:

```shell
curl -s https://netbird.example.com/oauth2/.well-known/openid-configuration | jq -r .issuer
# expected: https://netbird.example.com/oauth2
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://netbird.example.com/api/setup
# expected: 403 (the owner setup is only possible on the server itself)
curl -sI https://netbird.example.com/ | grep -iE '^(strict-transport|x-frame|x-content-type)'
# expected: three header lines
```

## 4. Create the owner

Until an owner exists, `POST /api/setup` creates one for anyone who reaches it.
The example blocks this path at the proxy, so create the owner on the server
itself:

```shell
read -rs -p 'Owner password: ' PW; echo
curl -sf -X POST http://127.0.0.1:8080/api/setup \
  -H 'Content-Type: application/json' \
  -d "{\"email\":\"admin@example.com\",\"password\":\"$PW\",\"name\":\"Admin\"}" >/dev/null \
  && echo created
unset PW
# expected: created
curl -s http://127.0.0.1:8080/api/instance | jq .setup_required
# expected: false
```

`read -s` keeps the password out of the shell history. Store it in a password
manager: the owner is also your emergency account when an external identity
provider fails ([operations](operations.md#emergency-login)).

## 5. First login and settings

Open `https://netbird.example.com` and log in as the owner. Recommended under
*Settings → Authentication*:

| Setting | Value | Why |
|---|---|---|
| User approval required | on | new users from an identity provider need approval |
| Peer session expiration | on, for example 7 days | peers that logged in with a user account log in again after this time; check the unit (hours or days) |

Under *Access Control → Policies*, the policy `Default` lets every peer reach
every other peer on all ports. Disable it before you add more than one user or
device, and create rules for what is actually needed.

## 6. Add a client

On a NixOS client, with a setup key from *Setup Keys* (one-off, short
validity) stored in a root-only file:

```nix
services.netbird.clients.wt0 = {
  port = 51820;
  openFirewall = true;
  # needed when the client cannot reach the internet before its first login
  config.ManagementURL = { Scheme = "https"; Host = "netbird.example.com:443"; };
  login.enable = true;
  login.setupKeyFile = "/var/lib/netbird-setup-key";
};
```

On other systems, or to log in with a user account instead of a setup key:

```shell
netbird up --management-url https://netbird.example.com
```

Check on the client:

```shell
netbird status   # (NixOS client module: netbird-wt0 status)
# expected: Management: Connected, Signal: Connected, a NetBird IP (100.x.y.z)
```

With *User approval required*, approve new users under *Team → Users*.

## 7. Check the connection between two peers

```shell
netbird status -d    # on peer A: lists peer B with its NetBird IP
ping -c 3 100.x.y.z  # NetBird IP of peer B
# expected: replies; the first ping may fail while the tunnel is set up
```

`netbird status -d` shows the connection type: **P2P** when the peers reach
each other directly over UDP, **Relayed** when traffic goes through the relay on
port 443. Only relayed connections usually mean that UDP 51820 is blocked by a
firewall on one of the clients.

## Next steps

- External identity provider (for example Keycloak): [operations](operations.md#external-identity-provider)
- Backups, updates, emergency login: [operations](operations.md)
- Error messages: [troubleshooting](troubleshooting.md)
