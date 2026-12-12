# Getting started

From an empty NixOS host to two peers that can ping each other. Every step
explains **what** you do and **why**, gives commands you can copy as they are,
says what you **should see**, and what to do **if not**. Do not skip the
checks: a problem is much easier to find in the step where it appears.

Tested with NixOS 26.11 and NetBird 0.82. The commands of this guide are run
by an automatic test ([`tests/guide.nix`](../tests/guide.nix)) with the local
setup from step 2, option B. Commands run as **root on the server** unless a
step says otherwise.

## Contents

1. [How it fits together](#1-how-it-fits-together)
2. [Choose a name and set it once](#2-choose-a-name-and-set-it-once)
3. [Check the prerequisites](#3-check-the-prerequisites)
4. [Import the module](#4-import-the-module)
5. [Create the three secrets](#5-create-the-three-secrets)
6. [Configure server, dashboard and Caddy](#6-configure-server-dashboard-and-caddy)
7. [Check from outside](#7-check-from-outside)
8. [Create the owner account](#8-create-the-owner-account)
9. [First login and safe settings](#9-first-login-and-safe-settings)
10. [Add the first client](#10-add-the-first-client)
11. [Add a second client and test the connection](#11-add-a-second-client-and-test-the-connection)
12. [Back up what matters](#12-back-up-what-matters)
13. [Common problems](#13-common-problems)

## 1. How it fits together

```
client ──TCP 443 (HTTPS, gRPC, WebSocket)──► Caddy ──► netbird-server :8080
client ──UDP 3478 (STUN)───────────────────────────────► netbird-server :3478
client ◄══WireGuard UDP 51820══► client   (direct, or through the relay on 443)
```

- **netbird-server** is one process: management, signal, relay, STUN and the
  login (an embedded identity provider). It speaks plain HTTP on port 8080.
- **Caddy** terminates TLS on 443 and forwards to 8080. The module can set it
  up for you (`caddy.enable`). Port 8080 itself is never opened to clients.
- **The dashboard** is a static web page that Caddy serves on the same domain.

You need one of two layouts:

| Layout | When | Example file |
|---|---|---|
| Everything on one host | the simplest case, start here | [`examples/caddy.nix`](../examples/caddy.nix) |
| Caddy on a separate proxy host | you already have a reverse proxy host | [`examples/proxy-host.nix`](../examples/proxy-host.nix) |

This guide uses the first layout. Notes for the second one are marked
**Separate proxy host**.

## 2. Choose a name and set it once

NetBird needs a **name** (not just an IP address) under which clients and the
browser reach the server, and a TLS certificate for that name. Pick one of
these:

| Situation | Name | Certificate | Reachable from |
|---|---|---|---|
| **A** You own a domain | `netbird.example.com` | Let's Encrypt, automatic | anywhere, if ports 80/443 and UDP 3478 are forwarded to the server |
| **B** No domain, only your local network | `netbird.home.arpa` | Caddy's own CA (`tls internal`) | your local network |
| **C** No domain, but access from outside later | a free dynamic DNS name | Let's Encrypt, automatic | anywhere |

If you are unsure, start with **B**: it needs no domain, no account and no
open ports to the internet. You can move to A or C later, but then all clients
have to log in again with the new address.

### B: local network without a domain

`home.arpa` is reserved for home networks (RFC 8375), so the name cannot clash
with a real domain. Avoid `.local`, which is used by mDNS and often fails.

1. **Make the name resolvable.** Every client must resolve
   `netbird.home.arpa` to the server's address. Either add a local DNS entry in
   your router or local DNS server (often under *DNS*, *Local DNS* or
   *Hostnames*), or, for a first test, add a line to `/etc/hosts` on each
   client (on Windows `C:\Windows\System32\drivers\etc\hosts`):

   ```shell
   # on each client, as root; replace 192.168.1.10 with the server's address
   echo '192.168.1.10 netbird.home.arpa' >> /etc/hosts
   getent hosts netbird.home.arpa
   ```

   - **Expected:** `192.168.1.10   netbird.home.arpa`.

   On NixOS clients, set it declaratively instead:
   `networking.hosts."192.168.1.10" = [ "netbird.home.arpa" ];`

2. **Use Caddy's own certificate.** Let's Encrypt cannot check a name that
   exists only in your network, so Caddy creates its own CA. You add this in
   step 6:

   ```nix
   services.caddy.virtualHosts."netbird.home.arpa".extraConfig = ''
     tls internal
   '';
   ```

3. **Make the clients trust that CA.** After step 6 the CA certificate is on
   the server. Find it:

   ```shell
   find /var/lib/caddy -name root.crt -path '*authorities/local*'
   ```

   Copy this file to every client and add it to the trusted certificates. On
   NixOS clients: `security.pki.certificateFiles = [ ./caddy-root.crt ];`. On
   other systems use the system's certificate store, and import it into the
   browser you use for the dashboard. Without this step, `netbird up` and the
   browser report a certificate error.

   The file contains only the public certificate; it is safe to copy. Never
   copy the `root.key` next to it.

### C: dynamic DNS

Dynamic DNS services give you a free name that follows your changing public
address (your router often has a built-in client). Then forward TCP 80, TCP 443
and UDP 3478 from the router to the server and continue as in **A**. Only do
this once the setup works in your local network, and enable a second login
factor before you open it to the internet.

### Set the name in the shell

The commands below use the shell variable `DOMAIN`. Set it in every terminal
you use (server and client), then you can copy the commands unchanged:

```shell
DOMAIN=netbird.example.com   # or netbird.home.arpa, or your dynamic DNS name
echo "$DOMAIN"
```

In the Nix snippets, replace `netbird.example.com` with the same name.

## 3. Check the prerequisites

**Why:** most failed installations fail here: a wrong DNS name, a closed port,
or a NixOS release without the package.

### 3.1 The package exists in your NixOS release

```shell
nix-instantiate --eval -E '(import <nixpkgs> { }).netbird-combined.version'
```

- **Expected:** a version such as `"0.82.0"`.
- **If not** (an error that `netbird-combined` is missing): your release is too
  old. NixOS 26.05 does not have the package; use 26.11 or newer.

With flakes, use `nix eval nixpkgs#netbird-combined.version` instead.

### 3.2 The domain points to the server

```shell
getent hosts "$DOMAIN"
ip -brief address
```

- **Expected:** the address from `getent` is one of the server's addresses (or
  the public address of your router, if it forwards the ports to the server).
- **If not:** fix the DNS record first (option B in step 2: the local DNS
  entry or `/etc/hosts`, here on the server too). Clients cannot connect
  without it, and with option A Caddy cannot get a certificate.

### 3.3 The ports can be reached

Clients need TCP 443 (and TCP 80 for the redirect to HTTPS and, with option A,
for some ACME challenges) and UDP 3478. The module opens them in the NixOS firewall
(`openFirewall = true`). If there is another firewall or a router in between,
open or forward the same ports there.

### 3.4 Tools for the checks

The checks use `curl` and `jq`. Without them on the server:

```shell
nix-shell -p curl jq
```

This opens a shell with both tools; leave it with `exit`.

## 4. Import the module

**Why:** NixOS only knows `services.netbird.combined` after the module is
imported.

### Without flakes (channels)

Get the hash of the release you want:

```shell
nix-prefetch-url --unpack https://github.com/NetworkBocian/nixos-netbird-combined/archive/refs/tags/v0.1.2.tar.gz
```

The last line is the hash (52 characters). Add this to
`/etc/nixos/configuration.nix` and put the hash in place of `<hash>`:

```nix
{ config, ... }:
let
  netbirdCombined = builtins.fetchTarball {
    url = "https://github.com/NetworkBocian/nixos-netbird-combined/archive/refs/tags/v0.1.2.tar.gz";
    sha256 = "<hash>";
  };
in
{
  imports = [ "${netbirdCombined}/modules/combined.nix" ];
  # ... the rest of your configuration
}
```

With the hash, Nix checks the download and never fetches a changed file.

### With flakes

See [README → With flakes](../README.md#with-flakes).

### Check

```shell
nix-instantiate --eval '<nixpkgs/nixos>' -A config.services.netbird.combined.enable
```

- **Expected:** `false` (the option exists, the service is not enabled yet).
- **If not** (`attribute 'combined' in selection path … not found`): the import
  is missing or in the wrong file.

## 5. Create the three secrets

**Why:** the server needs three secret values. The module reads them from
files and passes them to the service; they never end up in the Nix store,
which every user on the host can read.

| Secret | Format | What it protects | If it is lost or changed |
|---|---|---|---|
| `server.authSecret` | any string | signs the relay credentials | peers fetch new ones, harmless |
| `server.store.encryptionKey` | base64 of exactly 32 bytes | encrypted database fields (user e-mail addresses and names, invitations) | **those fields become unreadable**; back it up with the data |
| `server.auth.sessionCookieEncryptionKey` | base64 of 16, 24 or 32 bytes | dashboard login cookies | everyone has to log in again |

One command creates a suitable value for all three:

```shell
head -c 32 /dev/urandom | base64 -w0; echo
```

The output has 44 characters and ends with `=`. Never paste these values into
a chat, an issue or a configuration file.

### Option A: with a secret manager (recommended)

With [sops-nix](https://github.com/Mic92/sops-nix), put the three values into
your encrypted secrets file under the names below, then:

```nix
sops.secrets."netbird/auth-secret" = { };
sops.secrets."netbird/store-key" = { };
sops.secrets."netbird/cookie-key" = { };

services.netbird.combined.secretFiles = {
  "server.authSecret" = config.sops.secrets."netbird/auth-secret".path;
  "server.store.encryptionKey" = config.sops.secrets."netbird/store-key".path;
  "server.auth.sessionCookieEncryptionKey" = config.sops.secrets."netbird/cookie-key".path;
};
```

sops-nix makes the files readable by root only, which is enough.

### Option B: plain files on the server

Create the files once; they stay across reboots:

```shell
umask 077
mkdir -p /var/lib/netbird-secrets
for f in auth-secret store-key cookie-key; do
  head -c 32 /dev/urandom | base64 -w0 > /var/lib/netbird-secrets/$f
done
ls -l /var/lib/netbird-secrets
```

- **Expected:** three files, each `-rw------- 1 root root 44`.

Then point the module to them:

```nix
services.netbird.combined.secretFiles = {
  "server.authSecret" = "/var/lib/netbird-secrets/auth-secret";
  "server.store.encryptionKey" = "/var/lib/netbird-secrets/store-key";
  "server.auth.sessionCookieEncryptionKey" = "/var/lib/netbird-secrets/cookie-key";
};
```

### Check the store key

The service refuses to start if a secret file is empty or the store key is not
exactly base64 of 32 bytes (43 characters and `=`, no spaces). This checks it
without showing it; use the path of your store key file:

```shell
KEYFILE=/var/lib/netbird-secrets/store-key   # or /run/secrets/netbird/store-key with sops-nix
tr -d '\r\n' < "$KEYFILE" | grep -Eq '^[A-Za-z0-9+/]{43}=$' && echo "store key OK" || echo "store key WRONG"
```

- **Expected:** `store key OK`.
- **If not:** create the value again with the command above. Do this only
  before the first start; later a new key makes existing data unreadable.

## 6. Configure server, dashboard and Caddy

**Why:** this turns the service on, sets up Caddy with TLS and all routes, and
opens the needed ports.

Add this to your configuration (it is [`examples/caddy.nix`](../examples/caddy.nix)
with comments) and keep the `secretFiles` from step 5:

```nix
services.netbird.combined = {
  enable = true;
  domain = "netbird.example.com"; # your domain
  # secretFiles = { ... };        # from step 5

  # Caddy on this host: TLS, routes for gRPC, relay, API and login,
  # the dashboard, security headers, /api/setup blocked from outside
  caddy.enable = true;

  # 80/443 TCP for Caddy and 3478 UDP for STUN; 8080 stays closed
  openFirewall = true;
};
```

**Certificates.** Caddy gets a certificate through ACME (Let's Encrypt) when
the domain is public and port 80 or 443 is reachable from the internet. For a
local name (option B in step 2), use Caddy's internal CA or your own:

```nix
services.caddy.virtualHosts."netbird.example.com".extraConfig = ''
  tls internal
'';
```

With `tls internal` (or your own CA), every client must trust that CA,
otherwise `netbird up` fails with a certificate error; see step 2, option B.

**Separate proxy host:** on the server, leave out `caddy.enable` and set
`proxyAddresses = [ "<address of the proxy>/32" ];`. On the proxy host, use
[`examples/proxy-host.nix`](../examples/proxy-host.nix).

### Build first, then switch

`build` shows errors without changing the running system:

```shell
nixos-rebuild build
```

- **Expected:** ends with `Done. The new configuration is /nix/store/…`.
- **If not:** read the first line starting with `error:`. The module explains
  most mistakes itself (missing secret, missing domain, secret in the wrong
  place); see [troubleshooting → evaluation errors](troubleshooting.md#evaluation-errors-and-warnings).

Then activate it:

```shell
nixos-rebuild switch
```

### Check on the server

```shell
systemctl is-active netbird-server caddy
journalctl -u netbird-server -b --no-pager | grep -E ' (ERRO|FATL) '
ss -tlnup | grep -E ':(443|80|8080|3478) '
```

- **Expected:** `active` twice; no output from `journalctl`; ports 443, 80,
  8080 and 3478 (UDP) in the `ss` list. On a server **without internet
  access**, one line `ERRO version/update.go:…: failed to fetch version info`
  is normal: netbird-server checks `pkgs.netbird.io` for a newer version every
  30 minutes. It does not affect the service.
- **If `netbird-server` is not active:** show the reason with
  `journalctl -u netbird-server -b -n 30 --no-pager`. A message
  `netbird-server: …` comes from the module's checks (for example an empty
  secret file); see [troubleshooting → the server does not start](troubleshooting.md#the-server-does-not-start).
- **If `caddy` is not active:** `journalctl -u caddy -b -n 30 --no-pager`,
  usually a certificate or DNS problem.

## 7. Check from outside

**Why:** clients reach the server only through Caddy. These checks show that
the whole path works. Run them on **another machine** (with `DOMAIN` set, see
step 2).

```shell
curl -s "https://$DOMAIN/oauth2/.well-known/openid-configuration" | jq -r .issuer
```

- **Expected:** `https://netbird.example.com/oauth2` (your domain).
- **If `curl` reports a certificate problem:** the client does not trust the
  certificate (see *Certificates* in step 6).
- **If there is no answer:** check DNS and port 443 (step 3).

```shell
curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://$DOMAIN/api/setup"
```

- **Expected:** `403`. The owner setup is blocked from outside on purpose (step 8).

```shell
curl -sI "https://$DOMAIN/" | grep -iE '^(strict-transport|x-frame|x-content-type)'
```

- **Expected:** three header lines.

## 8. Create the owner account

**Why:** the first account (the *owner*) has all rights. As long as no owner
exists, `POST /api/setup` creates one **for anyone who reaches it**. Caddy
blocks this path from outside, so you create the owner on the server itself,
through `127.0.0.1:8080`.

Run this on the server. It asks for the password without showing it and keeps
it out of the shell history. The password needs at least 8 characters; any
characters are allowed.

```shell
OWNER_EMAIL=admin@example.com   # replace with your e-mail address
OWNER_NAME=Admin
read -rs -p 'Owner password: ' PW; echo
PW="$PW" jq -n --arg e "$OWNER_EMAIL" --arg n "$OWNER_NAME" '{email: $e, name: $n, password: env.PW}' \
  | curl -sf -X POST http://127.0.0.1:8080/api/setup -H 'Content-Type: application/json' -d @- >/dev/null \
  && echo created || echo FAILED
unset PW
```

- **Expected:** `created`.
- **If `FAILED`:** run the check below. If an owner already exists, setup is
  closed; log in with that account instead.

```shell
curl -s http://127.0.0.1:8080/api/instance | jq .setup_required
```

- **Expected:** `false` (an owner exists).

Store the password in a password manager. The owner is also your emergency
account if an external login provider fails later
([operations → emergency login](operations.md#emergency-login)).

## 9. First login and safe settings

Open `https://netbird.example.com` in a browser and log in with the owner's
e-mail address and password.

Then set, under *Settings → Authentication*:

| Setting | Value | Why |
|---|---|---|
| User approval required | on | new users from an identity provider need your approval first |
| Peer session expiration | on, for example 7 **days** | devices that logged in with a user account log in again after this time. The field has a unit selector: `7` with *Hours* means 7 hours |

And under *Access Control → Policies*: the policy **Default** lets every
device reach every other device on all ports. Before you add a second user or
more devices, disable it and create rules for what is actually needed (for
example: group `admins` may reach group `servers` on TCP 22).

## 10. Add the first client

A client logs in either with a **setup key** (good for servers, no browser
needed) or with a **user account** (good for laptops, opens a browser).

### 10.1 Create a setup key

In the dashboard: *Setup Keys → Create Setup Key*.

- **One-off:** on (the key works for one device only).
- **Expires in:** 1 day.
- Copy the key. It is shown only once.

### 10.2 NixOS client with the setup key

On the **client**, store the key in a root-only file. Paste it at the prompt;
it is not shown:

```shell
read -rs -p 'Setup key: ' KEY; echo
install -m 600 /dev/null /var/lib/netbird-setup-key
printf '%s' "$KEY" > /var/lib/netbird-setup-key
unset KEY
ls -l /var/lib/netbird-setup-key
```

- **Expected:** `-rw------- 1 root root …` with a size greater than 0.

Add to the client's configuration and run `nixos-rebuild switch`:

```nix
services.netbird.clients.wt0 = {
  port = 51820;
  openFirewall = true; # UDP 51820 for direct connections
  # the server to use from the first start on; without this, the client first
  # tries NetBird's cloud service and can hang when it is not reachable
  config.ManagementURL = { Scheme = "https"; Host = "netbird.example.com:443"; };
  login.enable = true;
  login.setupKeyFile = "/var/lib/netbird-setup-key";
};
```

### 10.3 Other systems, or a user account

Install the NetBird client for your system (see NetBird's documentation), then:

```shell
netbird up --management-url "https://$DOMAIN"
```

With a user account this opens a browser for the login. With *User approval
required* (step 9), approve the new user in the dashboard under *Team → Users*
and run `netbird up` again.

### 10.4 Check on the client

```shell
netbird status          # on NixOS with the module above: netbird-wt0 status
```

- **Expected:** `Management: Connected`, `Signal: Connected` and a NetBird IP
  such as `100.x.y.z/16`.
- **If `Management: Disconnected`:** the client cannot reach
  `https://netbird.example.com` (DNS, port 443, certificate); repeat step 7 on
  this client.
- **If it waits for approval:** approve the user (step 10.3).

The device now also appears in the dashboard under *Peers*. Delete the used
setup key there (*Setup Keys*), or let it expire.

## 11. Add a second client and test the connection

Repeat step 10 on a second device. Then, on the first one:

```shell
netbird status -d
```

- **Expected:** the second device in the list, with its NetBird IP.

Ping it, using that IP:

```shell
ping -c 3 100.x.y.z
```

- **Expected:** replies. The **first** ping often fails: the tunnel is only
  built when the first packet is sent. Try again.

`netbird status -d` also shows the connection type for each peer:

| Type | Meaning |
|---|---|
| **P2P** | the devices reach each other directly over UDP: fastest |
| **Relayed** | traffic goes through the relay on the server (port 443): works everywhere, but slower |

Only *Relayed* between devices in the same network usually means that UDP
51820 is blocked by a firewall on one of them.

If the ping works, the installation is complete.

## 12. Back up what matters

| What | Where | Why |
|---|---|---|
| The **store key** | your secret manager or `/var/lib/netbird-secrets/store-key` | without it, user names and e-mail addresses in the database are unreadable |
| The data | `/var/lib/private/netbird-server` (SQLite; with `database.createLocally` the PostgreSQL databases) | peers, users, policies, setup keys, settings |
| The owner password | password manager | emergency login |

Back up data and store key **together**; one without the other is not enough.
Details, restore and updates: [operations](operations.md#backups).

## 13. Common problems

| Symptom | Likely cause | Fix |
|---|---|---|
| `nixos-rebuild` stops with `services.netbird.combined: …` | the module found a configuration mistake | the message says what to change; [troubleshooting](troubleshooting.md#evaluation-errors-and-warnings) |
| `netbird-server` not active, log line `netbird-server: secret file … is empty` | secret file missing or empty | check the paths in `secretFiles` and step 5 |
| log line `… must be base64 of exactly 32 bytes` | wrong store key format | step 5, *Check the store key* |
| `curl` from outside: certificate error | client does not trust the certificate | step 6, *Certificates* |
| `POST /api/setup` from outside gives `403` | intended | create the owner on the server (step 8) |
| client `Management: Disconnected` | DNS, port 443 or certificate | step 7 on the client |
| peers only *Relayed* in the same network | UDP 51820 blocked on a client | open UDP 51820 (`openFirewall = true` on NixOS clients) |
| first `ping` fails | tunnel is built on the first packet | ping again |

More: [troubleshooting](troubleshooting.md).

## Next steps

- Log in through an external identity provider, for example Keycloak:
  [operations → external identity provider](operations.md#external-identity-provider)
- Backups, updates, emergency login, admin command: [operations](operations.md)
- What the module protects against, and what not: [security review](security-review.md)
