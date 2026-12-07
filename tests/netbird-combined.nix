# NixOS VM test for services.netbird.combined (netbird-server, combined
# management/signal/relay/STUN/embedded IdP).
#
# Topology: one server, two clients (nixpkgs client module). The clients are
# enrolled with a setup key that is created through the management API, so
# the test needs no external identity provider:
#   POST /api/setup (create_pat) -> personal access token -> POST /api/setup-keys
# Setup-time PAT issuance is enabled with the module option `setupPat`.
{ pkgs, lib, ... }:

let
  serverUrl = "http://server:8080";

  # The daemon must know the management URL before the first login: by default
  # it dials https://api.netbird.io (unreachable in the VM) and never reaches
  # "NeedsLogin", so the login unit would wait forever. config.json stores the
  # URL as a Go url.URL; the client module merges `config` into it at start.
  # The login unit of the client module then enrolls with the setup key file.
  client = {
    services.netbird.clients.wt0 = {
      port = 51820;
      openFirewall = true;
      config.ManagementURL = {
        Scheme = "http";
        Host = "server:8080";
      };
      environment.NB_MANAGEMENT_URL = serverUrl;
      login.enable = true;
      # written by the test script once the key exists; until then the
      # login unit fails to load the credential, which is expected
      login.setupKeyFile = "/root/setup-key";
    };
  };
in
{
  name = "netbird-combined";

  # TODO before submitting: same maintainers as the module
  meta.maintainers = [ ];

  nodes = {
    server =
      { config, pkgs, ... }:
      {
        # Secrets are generated at boot under /run, never in the Nix store.
        systemd.services.netbird-test-secrets = {
          wantedBy = [ "multi-user.target" ];
          before = [ "netbird-server.service" ];
          requiredBy = [ "netbird-server.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            install -d -m 0700 /run/netbird-test
            umask 077
            ${lib.getExe pkgs.openssl} rand -base64 32 > /run/netbird-test/auth-secret
            ${lib.getExe pkgs.openssl} rand -base64 32 > /run/netbird-test/store-key
          '';
        };

        services.netbird.combined = {
          enable = true;
          openFirewall = true;
          settings.server = {
            exposedAddress = serverUrl;
            auth.issuer = "${serverUrl}/oauth2";
            disableAnonymousMetrics = true;
          };
          secretFiles = {
            "server.authSecret" = "/run/netbird-test/auth-secret";
            "server.store.encryptionKey" = "/run/netbird-test/store-key";
          };
          setupPat = true;
          environment.NB_DISABLE_GEOLOCATION = "true"; # no internet in the VM
        };

        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
        ];
        virtualisation.memorySize = 1536;
      };

    client1 = {
      imports = [ client ];
      environment.systemPackages = [ pkgs.netcat ];
    };

    client2 = client;
  };

  testScript = ''
    import json

    server_url = "${serverUrl}"

    start_all()

    with subtest("server starts hardened"):
        server.wait_for_unit("netbird-server.service")
        server.wait_for_open_port(8080)
        server.succeed("systemctl show -p DynamicUser netbird-server | grep -qx DynamicUser=yes")
        server.succeed("pgrep -x netbird-server")
        server.fail("pgrep -u root -x netbird-server")
        # regression guard for the systemd hardening (1.2 with PrivateUsers=)
        exposure = float(server.succeed(
            "systemd-analyze security netbird-server | tail -n1 | grep -oE '[0-9]+\\.[0-9]+' | head -n1"
        ).strip())
        assert exposure <= 2.0, f"exposure level {exposure} > 2.0"

    with subtest("secrets are merged into the runtime config only"):
        # secret files come in via LoadCredential and end up in /run, mode 0600
        server.succeed("systemctl cat netbird-server | grep -q 'LoadCredential=.*/run/netbird-test/store-key'")
        server.succeed("test \"$(stat -c %a /run/netbird-server/config.yaml)\" = 600")
        server.succeed("grep -qF -- \"$(cat /run/netbird-test/store-key)\" /run/netbird-server/config.yaml")

    with subtest("ports and firewall"):
        server.wait_until_succeeds("ss -ulnp | grep -q ':3478 '")
        client1.wait_until_succeeds("nc -z -w 3 server 8080")
        # legacy gRPC port listens but must not be reachable from outside
        server.succeed("ss -tlnp | grep -q ':33073 '")
        client1.fail("nc -z -w 3 server 33073")

    with subtest("metrics endpoint"):
        server.wait_until_succeeds("curl -sf http://127.0.0.1:9090/metrics | grep -q '^# HELP'")
        # the metrics port is not opened in the firewall
        client1.fail("nc -z -w 3 server 9090")

    with subtest("embedded IdP issuer"):
        issuer = server.succeed(
            f"curl -sf {server_url}/oauth2/.well-known/openid-configuration | jq -r .issuer"
        ).strip()
        assert issuer == f"{server_url}/oauth2", issuer

    with subtest("instance setup and setup key via API"):
        setup = json.dumps({
            "email": "admin@netbird.test",
            "password": "Netbird-VM-Test-Passw0rd!",
            "name": "VM Test Admin",
            "create_pat": True,
            "pat_expire_in": 1,
        })
        resp = json.loads(server.succeed(
            f"curl -sf -X POST {server_url}/api/setup -H 'Content-Type: application/json' -d '{setup}'"
        ))
        pat = resp["personal_access_token"]
        auth = f"-H 'Authorization: Token {pat}'"

        key_req = json.dumps({
            "name": "vm-test",
            "type": "reusable",
            "expires_in": 86400,
            "auto_groups": [],
            "usage_limit": 0,
        })
        key = json.loads(server.succeed(
            f"curl -sf -X POST {server_url}/api/setup-keys {auth} "
            f"-H 'Content-Type: application/json' -d '{key_req}'"
        ))["key"]

    with subtest("admin command (netbird-server-admin)"):
        print(server.succeed("netbird-server-admin mfa status"))
        print(server.succeed("netbird-server-admin token create --name vm-test"))
        server.succeed(
            "echo 'Another-VM-Test-Passw0rd!'"
            " | netbird-server-admin user change-password --email admin@netbird.test --password-file -"
        )
        # root only
        status, out = server.execute("runuser -u nobody -- netbird-server-admin mfa status 2>&1")
        print(out)
        assert status != 0 and "run as root" in out, f"exit {status}: {out}"
        # its rendered configuration is gone, the service's own is untouched
        server.fail("ls -d /run/netbird-server-admin-*")
        server.succeed("test -s /run/netbird-server/config.yaml")
        server.succeed("systemctl is-active netbird-server.service")

    ips = {}
    for client in [client1, client2]:
        with subtest(f"{client.name} enrolls with the setup key"):
            client.wait_for_unit("netbird-wt0.service")
            client.succeed(f"install -m 0600 /dev/null /root/setup-key && echo '{key}' > /root/setup-key")
            client.succeed("systemctl restart netbird-wt0-login.service", timeout=180)
            client.wait_until_succeeds("netbird-wt0 status | grep -q 'Management: Connected'", timeout=120)
            ips[client.name] = client.succeed("netbird-wt0 status --ipv4").strip()
            assert ips[client.name].startswith("100."), ips[client.name]

    def ping_both():
        client1.wait_until_succeeds(f"ping -c 1 -W 2 {ips['client2']}", timeout=180)
        client2.wait_until_succeeds(f"ping -c 1 -W 2 {ips['client1']}", timeout=180)

    with subtest("clients reach each other over NetBird"):
        ping_both()

    with subtest("state survives a server restart (stable store key)"):
        server.systemctl("restart netbird-server.service")
        server.wait_for_unit("netbird-server.service")
        server.wait_for_open_port(8080)
        peers = json.loads(server.succeed(f"curl -sf {server_url}/api/peers {auth}"))
        assert len(peers) == 2, peers
        # user e-mail and name are encrypted with store.encryptionKey;
        # reading them back proves the key was not regenerated
        users = json.loads(server.succeed(f"curl -sf {server_url}/api/users {auth}"))
        assert any(u["email"] == "admin@netbird.test" for u in users), users
        ping_both()

    with subtest("an empty store key is refused instead of replaced (fail closed)"):
        server.succeed("cp /run/netbird-test/store-key /run/netbird-test/store-key.bak")
        server.succeed(": > /run/netbird-test/store-key")
        server.fail("systemctl restart netbird-server.service")
        server.succeed(
            "journalctl -u netbird-server.service -b"
            " | grep -q 'secret file for server.store.encryptionKey is empty'"
        )
        server.succeed("mv /run/netbird-test/store-key.bak /run/netbird-test/store-key")
        server.succeed("systemctl reset-failed netbird-server.service")
        server.systemctl("restart netbird-server.service")
        server.wait_for_unit("netbird-server.service")
        server.wait_for_open_port(8080)
        users = json.loads(server.succeed(f"curl -sf {server_url}/api/users {auth}"))
        assert any(u["email"] == "admin@netbird.test" for u in users), users

    with subtest("logs: no secrets in the journal, admin commands are recorded"):
        journal = "journalctl -b --no-pager"
        server.fail(f"{journal} | grep -qF -f /run/netbird-test/store-key")
        server.fail(f"{journal} | grep -qF -f /run/netbird-test/auth-secret")
        for value in [pat, "Netbird-VM-Test-Passw0rd!", "Another-VM-Test-Passw0rd!"]:
            server.fail(f"{journal} | grep -qF -- '{value}'")
        # audit line of netbird-server-admin: who ran which subcommand, no values
        server.succeed(f"{journal} -t netbird-server-admin | grep -q 'run by root: user change-password'")
        print(server.succeed(f"{journal} -t netbird-server-admin"))
        # the setup key on the clients (printed only)
        for c in [client1, client2]:
            found = c.execute(f"{journal} | grep -qF -- '{key}'")[0] == 0
            print(f"DIAG setup key in the journal of {c.name}: {'FOUND' if found else 'no'}")
  '';
}
