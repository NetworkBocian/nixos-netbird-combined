# Operations

Running the server day to day. Paths assume the module's defaults. Commands run
as root on the server.

## Where things are

| What | Where |
|---|---|
| State (SQLite databases, GeoLite files) | `/var/lib/netbird-server`, a symlink to `/var/lib/private/netbird-server` (`DynamicUser=`); with `database.createLocally` a plain directory, the data in PostgreSQL |
| Rendered configuration (contains the secrets) | `/run/netbird-server/config.yaml`, mode 0600, removed when the service stops |
| Logs | `journalctl -u netbird-server` |
| Ports | 8080/tcp (HTTP, gRPC, relay, IdP), 3478/udp (STUN), 9090/tcp (metrics), 33073/tcp (legacy gRPC) |

Show the rendered configuration without the secrets:

```shell
jq 'del(.server.authSecret, .server.store.encryptionKey, .server.auth.sessionCookieEncryptionKey, .server.auth.owner.password)' \
  /run/netbird-server/config.yaml
```

(The file is JSON, which is valid YAML.) Never print it with `cat`.

## Backups

Back up `/var/lib/private/netbird-server` **and** the store key. A backup
without the store key restores peers and policies, but not the encrypted user
fields.

For a consistent copy of the SQLite databases, stop the service or take a file
system snapshot:

```shell
systemctl stop netbird-server
# back up /var/lib/private/netbird-server with your backup tool
systemctl start netbird-server
```

With `database.createLocally`, back up the PostgreSQL databases
`netbird-server`, `netbird-server-events` and `netbird-server-auth` instead
(for example with `services.postgresqlBackup`), plus the store key.

Settings made in the dashboard (identity providers, users, policies, setup
keys) live only in the database, not in your Nix configuration. The backup is
their only copy.

## Restore

1. Stop the service: `systemctl stop netbird-server`
2. Restore the directory to `/var/lib/private/netbird-server`.
3. Make sure `secretFiles` points to the **same** store key as at backup time.
4. Start: `systemctl start netbird-server`
5. Check: the dashboard lists your users with their e-mail addresses (this
   proves the store key matches), and existing peers reconnect without a new
   login.

## Updates

NetBird is updated with your nixpkgs (channel or flake input).

1. Back up first (see above).
2. Update nixpkgs and rebuild.
3. Check the version and the log:
   ```shell
   systemctl show -p ExecStart netbird-server | grep -o 'netbird-combined-[0-9.]*'
   # shows the running version, for example netbird-combined-0.82.0
   journalctl -u netbird-server -b --no-pager | grep -E ' (ERRO|FATL) '
   ```
4. Refresh the GeoLite databases (next section), as the module does not
   download newer ones by itself.

Release notes of NetBird list configuration changes of the combined server;
check them before larger version jumps.

### Rolling back

netbird-server migrates its database schema at start when a new version needs
it. A NixOS rollback (`nixos-rebuild switch --rollback` or an older boot entry)
brings back the old program, **not the old database**. An older version may
then fail to start or misread data written by the newer one.

To go back to an older version safely:

1. Stop the service: `systemctl stop netbird-server`
2. Roll back NixOS.
3. Restore the backup taken **before** the update (see [Restore](#restore)),
   with the same store key.
4. Start the service and check the log.

Changes made in the dashboard between the update and the rollback are lost.

## Refreshing the GeoLite databases

With `settings.server.disableGeoliteUpdate = true` (the module's default),
netbird-server keeps the files it has. Missing files are downloaded at the next
start, so refreshing means moving them away (needs internet access):

```shell
mkdir -p /root/geolite-old
mv /var/lib/private/netbird-server/GeoLite2-City_*.mmdb \
   /var/lib/private/netbird-server/geonames_*.db /root/geolite-old/
systemctl restart netbird-server
sleep 30
ls /var/lib/private/netbird-server | grep -E 'GeoLite2|geonames'   # expected: both files again
systemctl is-active netbird-server                               # expected: active
rm -rf /root/geolite-old
```

If the service does not come back, move the old files back and restart.

## Rotating secrets

| Secret | Rotate? | Effect |
|---|---|---|
| `server.authSecret` | yes | peers fetch new relay credentials |
| `server.auth.sessionCookieEncryptionKey` | yes | everyone is logged out of the dashboard; use it to end all sessions at once |
| `server.store.encryptionKey` | **no** | NetBird 0.82 has no re-encryption; a new key makes the encrypted fields unreadable |

The configuration is rendered from the secret files at every start, so a
changed secret takes effect only after `systemctl restart netbird-server`.
With sops-nix, let it restart the service for you:
`sops.secrets."netbird/auth-secret".restartUnits = [ "netbird-server.service" ];`

## External identity provider

The combined server always runs its embedded identity provider (Dex). Other
providers are added **behind** it, in the dashboard, not in the Nix
configuration. Example with Keycloak:

1. **In Keycloak**, create an OpenID Connect client (for example `netbird`)
   with client authentication on and only the standard flow enabled.
2. **In NetBird**, *Settings → Identity Providers → Add*: type Keycloak or
   generic OIDC, issuer `https://<keycloak>/realms/<realm>`, client ID. The
   dialog shows the redirect URI.
3. **In Keycloak**, enter exactly that redirect URI and copy the client secret
   into the NetBird dialog (not into a file or your repository).
4. If the login ends with "Internal Server Error" and the log of netbird-server
   says `missing "name" claim`, add a mapper in Keycloak that puts the user name
   into the `name` claim of the ID token.
5. Keep the data minimal: send only the claims NetBird needs (`openid`,
   `email`, `profile` and the groups you use); in Keycloak, turn
   "Full scope allowed" off for the client.
6. Log out, log in with the new provider, and approve the user as owner under
   *Team → Users*.
7. Optional: hide the local login with
   `settings.server.auth.localAuthDisabled = true` once the provider works.
   netbird-server does not start with local login disabled and no other
   provider.

If the provider runs on the same host and starts later than netbird-server,
the log shows a connector error at boot; logins work once the provider is up.

## Emergency login

When the external identity provider is down and the local login is hidden:

1. Set `settings.server.auth.localAuthDisabled = false` and rebuild.
2. Log in with the owner's e-mail address and password.
3. Set it back to `true` when the provider works again.

Peers that are already connected stay connected while the identity provider is
down; only new logins need it.

## Admin command

`netbird-server-admin` runs `netbird-server admin …` as root with the
service's user, configuration and secrets (option `adminCommand`, on by
default). It works while the service is running.

| Task | Command |
|---|---|
| reset a forgotten password of a local user (for example the owner) | `netbird-server-admin user change-password --email <e-mail> --password-file -`, then type the password and press Ctrl+D |
| multi-factor authentication for local users | `netbird-server-admin mfa status`, `… mfa enable`, `… mfa disable` |
| reset the MFA enrollment of a user who lost the device | `netbird-server-admin user reset-mfa --email <e-mail>` |
| tokens for NetBird's own reverse proxy | `netbird-server-admin token create --name <name>`, `… token list`, `… token revoke <id>` |
| all commands | `netbird-server-admin --help` |

Pass passwords with `--password-file -` (standard input) rather than
`--password`, so they do not end up in the shell history or the process list.

## Diagnostics

```shell
systemctl status netbird-server --no-pager
journalctl -u netbird-server -b -n 50 --no-pager
journalctl -u netbird-server -b --no-pager | grep -E ' (ERRO|WARN|FATL) '
ss -tlnup | grep netbird-server
```

NetBird writes log levels as `ERRO`, `WARN`, `INFO`, not `level=error`.
On clients: `netbird status -d` and `journalctl -u netbird-<name>`.
