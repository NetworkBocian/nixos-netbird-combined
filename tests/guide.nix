# NixOS VM test: follows docs/getting-started.md, local layout without a domain
# (option B in step 2): name netbird.home.arpa, Caddy with `tls internal`,
# clients that trust Caddy's CA.
#
# The commands from the guide are run as they are written there. Each one is
# taken from this file and checked to appear unchanged in the guide (`fromGuide`),
# so the evaluation fails if the guide changes and this test is not updated.
#
# Deviations from the guide, because a test has no browser and no internet:
#   - the setup keys come from the API (owner created with setupPat) instead of
#     the dashboard; for that, the store is reset after the guide's owner step
#   - NB_DISABLE_GEOLOCATION=true (no download of the GeoLite databases)
#   - client2 simulates a system without NixOS' read-only /etc/hosts
#   - the clients add Caddy's CA to the system bundle at runtime, as the guide
#     describes for systems other than NixOS (the CA only exists once Caddy runs)
#   - not covered: step 3.1/4 (nix-instantiate, checked separately), the
#     nixos-rebuild commands, the dashboard steps (9, 10.1, 10.3)
# License: MIT
{ pkgs, lib, ... }:

let
  domain = "netbird.home.arpa";
  guide = builtins.readFile ../docs/getting-started.md;

  # a command block from the guide; fails at evaluation time if the guide no
  # longer contains it word for word
  fromGuide =
    name: text:
    assert lib.assertMsg (lib.hasInfix text guide)
      "tests/guide.nix: the block '${name}' is no longer in docs/getting-started.md; update the test";
    pkgs.writeText "guide-${name}.sh" text;

  # step 5, option B
  secretsCmd = fromGuide "secrets" ''
    umask 077
    mkdir -p /var/lib/netbird-secrets
    for f in auth-secret store-key cookie-key; do
      head -c 32 /dev/urandom | base64 -w0 > /var/lib/netbird-secrets/$f
    done
    ls -l /var/lib/netbird-secrets
  '';

  # step 5, check of the store key
  storeKeyCheck = fromGuide "store-key-check" ''
    tr -d '\r\n' < "$KEYFILE" | grep -Eq '^[A-Za-z0-9+/]{43}=$' && echo "store key OK" || echo "store key WRONG"
  '';

  # step 6, checks on the server
  serverChecks = fromGuide "server-checks" ''
    systemctl is-active netbird-server caddy
    journalctl -u netbird-server -b --no-pager | grep -E ' (ERRO|FATL) '
    ss -tlnup | grep -E ':(443|80|8080|3478) '
  '';

  # step 7, checks from outside
  issuerCheck = fromGuide "issuer" ''
    curl -s "https://$DOMAIN/oauth2/.well-known/openid-configuration" | jq -r .issuer
  '';
  setupBlockedCheck = fromGuide "setup-blocked" ''
    curl -s -o /dev/null -w '%{http_code}\n' -X POST "https://$DOMAIN/api/setup"
  '';
  headersCheck = fromGuide "headers" ''
    curl -sI "https://$DOMAIN/" | grep -iE '^(strict-transport|x-frame|x-content-type)'
  '';

  # step 8, owner
  ownerCmd = fromGuide "owner" ''
    OWNER_EMAIL=admin@example.com   # replace with your e-mail address
    OWNER_NAME=Admin
    read -rs -p 'Owner password: ' PW; echo
    PW="$PW" jq -n --arg e "$OWNER_EMAIL" --arg n "$OWNER_NAME" '{email: $e, name: $n, password: env.PW}' \
      | curl -sf -X POST http://127.0.0.1:8080/api/setup -H 'Content-Type: application/json' -d @- >/dev/null \
      && echo created || echo FAILED
    unset PW
  '';
  ownerCheck = fromGuide "owner-check" ''
    curl -s http://127.0.0.1:8080/api/instance | jq .setup_required
  '';

  # step 2, option B: CA file of Caddy
  caFind = fromGuide "ca-find" ''
    find /var/lib/caddy -name root.crt -path '*authorities/local*'
  '';
  # step 2, option B: /etc/hosts on systems without NixOS (address replaced below)
  hostsLine = "echo '192.168.1.10 netbird.home.arpa' >> /etc/hosts";
  hostsCheck =
    assert lib.hasInfix hostsLine guide;
    true;

  # step 10.2, setup key file on the client
  setupKeyCmd = fromGuide "setup-key" ''
    read -rs -p 'Setup key: ' KEY; echo
    install -m 600 /dev/null /var/lib/netbird-setup-key
    printf '%s' "$KEY" > /var/lib/netbird-setup-key
    unset KEY
    ls -l /var/lib/netbird-setup-key
  '';

  # a password with characters that break hand-written JSON
  ownerPassword = ''Gu1de "test" \pass$word 'x' !'';

  # checks the stored bcrypt hash against the password (Dex keeps it in idp.db)
  checkPassword = pkgs.writeScript "check-owner-password" ''
    #!${pkgs.python3.withPackages (ps: [ ps.bcrypt ])}/bin/python3
    import sqlite3, sys, bcrypt
    pw = open(sys.argv[1], "rb").read().rstrip(b"\n")
    db = sqlite3.connect("/var/lib/private/netbird-server/idp.db")
    rows = db.execute("select hash from password where email = 'admin@example.com'").fetchall()
    assert len(rows) == 1, rows
    h = rows[0][0]
    h = h if isinstance(h, bytes) else h.encode()
    print("password matches" if bcrypt.checkpw(pw, h) else "password DIFFERENT")
  '';

  common = {
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
      pkgs.iproute2
    ];
  };

  # NixOS client as in step 10.2
  clientConfig = {
    imports = [ common ];
    services.netbird.clients.wt0 = {
      port = 51820;
      openFirewall = true;
      config.ManagementURL = {
        Scheme = "https";
        Host = "${domain}:443";
      };
      login.enable = true;
      login.setupKeyFile = "/var/lib/netbird-setup-key";
    };
  };
in
assert hostsCheck;
{
  name = "netbird-combined-guide";

  meta.maintainers = [ ];

  nodes = {
    server =
      { nodes, ... }:
      {
        imports = [ common ];
        # step 2, option B: the name also on the server (step 3.2)
        networking.hosts.${nodes.server.networking.primaryIPAddress} = [ domain ];

        # step 5, option B: the guide's commands, run once before the service
        systemd.services.netbird-guide-secrets = {
          wantedBy = [ "multi-user.target" ];
          before = [ "netbird-server.service" ];
          requiredBy = [ "netbird-server.service" ];
          path = [ pkgs.coreutils ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = "test -e /var/lib/netbird-secrets || source ${secretsCmd}";
        };

        # step 6 (examples/caddy.nix) with the secret files of step 5
        services.netbird.combined = {
          enable = true;
          inherit domain;
          caddy.enable = true;
          openFirewall = true;
          secretFiles = {
            "server.authSecret" = "/var/lib/netbird-secrets/auth-secret";
            "server.store.encryptionKey" = "/var/lib/netbird-secrets/store-key";
            "server.auth.sessionCookieEncryptionKey" = "/var/lib/netbird-secrets/cookie-key";
          };
          # test only: owner with a token after the store reset, no internet
          setupPat = true;
          environment.NB_DISABLE_GEOLOCATION = "true";
        };
        # step 2, option B / step 6: Caddy's own CA
        services.caddy.virtualHosts.${domain}.extraConfig = ''
          tls internal
        '';
        environment.systemPackages = [ pkgs.sqlite ];
        virtualisation.memorySize = 1536;
      };

    # NixOS client: name through networking.hosts (step 2, option B)
    client1 =
      { nodes, ... }:
      {
        imports = [ clientConfig ];
        networking.hosts.${nodes.server.networking.primaryIPAddress} = [ domain ];
      };

    # client without the NixOS hosts option: name through /etc/hosts at runtime
    client2 = clientConfig;
  };

  testScript =
    { nodes, ... }:
    ''
      import json, shlex

      server_ip = "${nodes.server.networking.primaryIPAddress}"
      env = "DOMAIN=${domain}; source "

      start_all()

      with subtest("step 5: secrets created as in the guide"):
          server.wait_for_unit("netbird-guide-secrets.service")
          listing = server.succeed("ls -l /var/lib/netbird-secrets")
          print(listing)
          files = [l for l in listing.splitlines() if l.startswith("-")]
          assert len(files) == 3, listing
          for l in files:
              assert l.startswith("-rw------- 1 root root 44 "), l
          out = server.succeed(
              "KEYFILE=/var/lib/netbird-secrets/store-key; source ${storeKeyCheck}"
          ).strip()
          assert out == "store key OK", out
          # the check also rejects a wrong key
          out = server.succeed(
              "printf 'too-short' > /tmp/bad; KEYFILE=/tmp/bad; source ${storeKeyCheck}"
          ).strip()
          assert out == "store key WRONG", out

      with subtest("step 6: checks on the server"):
          server.wait_for_unit("netbird-server.service")
          server.wait_for_unit("caddy.service")
          server.wait_for_open_port(443)
          server.wait_for_open_port(8080)
          out = server.succeed("bash ${serverChecks} || true")
          print(out)
          lines = out.splitlines()
          assert lines[0:2] == ["active", "active"], out
          errors = [l for l in lines if " FATL " in l]
          assert not errors, errors
          # without internet, the version check fails; the guide mentions it
          erro = [l for l in lines if " ERRO " in l]
          print("DIAG ERRO lines in the journal: " + str(len(erro)))
          unexpected = [l for l in erro if "failed to fetch version info" not in l]
          assert not unexpected, unexpected
          for port in [":443 ", ":80 ", ":8080 ", ":3478 "]:
              assert any(port in l for l in lines), f"port {port} not listening"

      with subtest("step 2 B: Caddy's CA is where the guide says"):
          server.wait_until_succeeds("bash ${caFind} | grep -q root.crt", timeout=60)
          ca = server.succeed("bash ${caFind} | head -n1").strip()
          print(ca)
          ca_pem = server.succeed(f"cat {ca}")
          assert "BEGIN CERTIFICATE" in ca_pem, ca_pem

      def trust_ca(m):
          # add the CA to the system bundle, as on a system without NixOS
          m.succeed(f"printf '%s' {shlex.quote(ca_pem)} > /tmp/caddy-root.crt")
          m.succeed(
              "b=$(readlink -f /etc/ssl/certs/ca-certificates.crt);"
              " cat $b /tmp/caddy-root.crt > /tmp/bundle.crt;"
              " rm /etc/ssl/certs/ca-certificates.crt;"
              " cp /tmp/bundle.crt /etc/ssl/certs/ca-certificates.crt"
          )

      with subtest("step 2 B: name through /etc/hosts on client2"):
          client2.wait_for_unit("multi-user.target")
          client2.succeed("cp --remove-destination $(readlink -f /etc/hosts) /etc/hosts")
          client2.succeed(${builtins.toJSON hostsLine}.replace("192.168.1.10", server_ip))
          out = client2.succeed("getent hosts ${domain}").split()
          assert out[0] == server_ip, out

      for c in [client1, client2]:
          c.wait_for_unit("multi-user.target")
          trust_ca(c)

      with subtest("step 7: checks from outside"):
          issuer = client1.succeed(env + "${issuerCheck}").strip()
          assert issuer == "https://${domain}/oauth2", issuer
          code = client1.succeed(env + "${setupBlockedCheck}").strip()
          assert code == "403", code
          headers = client1.succeed(env + "${headersCheck}").strip().splitlines()
          print(headers)
          assert len(headers) == 3, headers

      with subtest("step 8: owner as in the guide, password with special characters"):
          server.succeed("printf '%s\\n' " + shlex.quote(${builtins.toJSON ownerPassword}) + " > /tmp/pw")
          out = server.succeed("bash ${ownerCmd} < /tmp/pw").strip()
          print(out)
          assert out.endswith("created"), out
          out = server.succeed("bash ${ownerCheck}").strip()
          assert out == "false", out
          out = server.succeed("${checkPassword} /tmp/pw").strip()
          assert out == "password matches", out
          # a second owner is refused
          out = server.succeed("bash ${ownerCmd} < /tmp/pw").strip()
          assert out.endswith("FAILED"), out

      with subtest("store reset, owner with a token for the setup keys (test only)"):
          server.succeed(
              "systemctl stop netbird-server; rm -f /var/lib/private/netbird-server/*.db;"
              " systemctl start netbird-server"
          )
          server.wait_until_succeeds(
              "curl -sf http://127.0.0.1:8080/api/instance | jq -e '.setup_required == true'", timeout=60
          )
          setup = json.dumps({
              "email": "token@example.com",
              "password": "Guide-Token-Passw0rd",
              "name": "Token",
              "create_pat": True,
              "pat_expire_in": 1,
          })
          pat = json.loads(server.succeed(
              f"curl -sf -X POST http://127.0.0.1:8080/api/setup -H 'Content-Type: application/json' -d '{setup}'"
          ))["personal_access_token"]
          keys = {}
          for c in [client1, client2]:
              req = json.dumps({
                  "name": c.name,
                  "type": "one-off",
                  "expires_in": 86400,
                  "auto_groups": [],
                  "usage_limit": 1,
              })
              keys[c.name] = json.loads(server.succeed(
                  f"curl -sf -X POST http://127.0.0.1:8080/api/setup-keys -H 'Authorization: Token {pat}'"
                  f" -H 'Content-Type: application/json' -d '{req}'"
              ))["key"]

      ips = {}
      with subtest("step 10: clients join with the setup key file from the guide"):
          for c in [client1, client2]:
              c.succeed(f"printf '%s\\n' {shlex.quote(keys[c.name])} > /tmp/key")
              out = c.succeed("bash ${setupKeyCmd} < /tmp/key")
              print(out)
              assert "-rw------- 1 root root" in out, out
              # restart: the daemon reads the CA bundle only at start
              c.succeed("systemctl restart netbird-wt0.service")
              c.succeed("systemctl restart netbird-wt0-login.service", timeout=180)
              c.wait_until_succeeds("netbird-wt0 status | grep -q 'Management: Connected'", timeout=120)
              c.wait_until_succeeds("netbird-wt0 status | grep -q 'Signal: Connected'", timeout=60)
              ips[c.name] = c.succeed("netbird-wt0 status --ipv4").strip()
          print(ips)

      with subtest("step 11: the peers see and reach each other"):
          client1.wait_until_succeeds(f"netbird-wt0 status -d | grep -qF '{ips['client2']}'", timeout=120)
          client1.wait_until_succeeds(f"ping -c 1 -W 2 {ips['client2']}", timeout=180)
          client2.wait_until_succeeds(f"ping -c 1 -W 2 {ips['client1']}", timeout=180)
          print(client1.succeed("netbird-wt0 status -d"))
    '';
}
