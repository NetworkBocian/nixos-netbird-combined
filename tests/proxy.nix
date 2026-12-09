# NixOS VM test: netbird-server behind Caddy on a separate proxy host.
#
# Topology:
#   server  netbird-server, port 8080 open for the proxy only (proxyAddresses)
#   proxy   Caddy part of the module (TLS with a test CA) and the dashboard
#   client  NetBird client, reaches the server only through https://netbird.test
#
# Checks the Caddy routes (gRPC over h2c, API, IdP), the blocked owner setup,
# the security headers, the firewall restriction and setupPat. The test
# certificates are generated at build time and are only used in this test.
# License: MIT
{ pkgs, lib, ... }:

let
  domain = "netbird.test";

  certs = pkgs.runCommand "netbird-test-certs" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
      -subj "/CN=NetBird test CA" -keyout ca.key -out $out/ca.pem \
      -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign"
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
      -subj "/CN=${domain}" -keyout $out/key.pem -out cert.csr
    printf 'subjectAltName=DNS:${domain}\nextendedKeyUsage=serverAuth\n' > ext.cnf
    openssl x509 -req -in cert.csr -CA $out/ca.pem -CAkey ca.key -CAcreateserial \
      -days 3650 -extfile ext.cnf -out $out/cert.pem
  '';

  # every node resolves the domain to the proxy and trusts the test CA
  common =
    { nodes, ... }:
    {
      networking.hosts.${nodes.proxy.networking.primaryIPAddress} = [ domain ];
      security.pki.certificateFiles = [ "${certs}/ca.pem" ];
      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        pkgs.netcat
      ];
    };
in
{
  name = "netbird-combined-proxy";

  meta.maintainers = [ ];

  nodes = {
    server =
      { nodes, ... }:
      {
        imports = [ common ];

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
          inherit domain;
          openFirewall = true; # STUN; 8080 only for proxyAddresses
          proxyAddresses = [ "${nodes.proxy.networking.primaryIPAddress}/32" ];
          setupPat = true;
          settings.server.disableAnonymousMetrics = true;
          secretFiles = {
            "server.authSecret" = "/run/netbird-test/auth-secret";
            "server.store.encryptionKey" = "/run/netbird-test/store-key";
          };
          environment.NB_DISABLE_GEOLOCATION = "true"; # no internet in the VM
        };
        # tcpdump: shows which X-Forwarded-For the proxy sends upstream
        environment.systemPackages = [ pkgs.tcpdump ];
        virtualisation.memorySize = 1536;
      };

    proxy =
      { nodes, ... }:
      {
        imports = [ common ];
        services.netbird.combined = {
          inherit domain;
          caddy = {
            enable = true;
            backend = "${nodes.server.networking.primaryIPAddress}:8080";
          };
        };
        # test certificate instead of ACME
        services.caddy.virtualHosts.${domain}.extraConfig = lib.mkAfter ''
          tls ${certs}/cert.pem ${certs}/key.pem
        '';
        networking.firewall.allowedTCPPorts = [
          80
          443
        ];
      };

    client = {
      imports = [ common ];
      services.netbird.clients.wt0 = {
        port = 51820;
        openFirewall = true;
        config.ManagementURL = {
          Scheme = "https";
          Host = "${domain}:443";
        };
        environment.NB_MANAGEMENT_URL = "https://${domain}:443";
        login.enable = true;
        login.setupKeyFile = "/root/setup-key";
      };
    };
  };

  testScript =
    { nodes, ... }:
    ''
      import json

      server_ip = "${nodes.server.networking.primaryIPAddress}"
      proxy_ip = "${nodes.proxy.networking.primaryIPAddress}"
      client_ip = "${nodes.client.networking.primaryIPAddress}"
      url = "https://${domain}"
      local = "http://127.0.0.1:8080"

      start_all()

      with subtest("server and proxy start"):
          server.wait_for_unit("netbird-server.service")
          server.wait_for_open_port(8080)
          proxy.wait_for_unit("caddy.service")
          proxy.wait_for_open_port(443)

      with subtest("port 8080 is open for the proxy only"):
          proxy.wait_until_succeeds(f"nc -z -w 3 {server_ip} 8080")
          client.fail(f"nc -z -w 3 {server_ip} 8080")
          server.succeed(f"iptables -S nixos-fw | grep -- '-s {proxy_ip}/32' | grep -q -- '--dport 8080'")

      with subtest("embedded IdP through the proxy"):
          issuer = client.wait_until_succeeds(
              f"curl -sf {url}/oauth2/.well-known/openid-configuration | jq -er .issuer"
          ).strip()
          assert issuer == f"{url}/oauth2", issuer

      with subtest("owner setup is blocked at the proxy"):
          code = client.succeed(
              f"curl -s -o /dev/null -w '%{{http_code}}' -X POST {url}/api/setup"
              " -H 'Content-Type: application/json' -d '{}'"
          ).strip()
          assert code == "403", code

      with subtest("dashboard and security headers"):
          client.succeed(f"curl -sf {url}/ | grep -qi '<html'")
          headers = client.succeed(f"curl -sfI {url}/").lower()
          print(headers)
          for h in [
              "strict-transport-security: max-age=31536000",
              "x-content-type-options: nosniff",
              "x-frame-options: sameorigin",
              "referrer-policy: strict-origin-when-cross-origin",
          ]:
              assert h in headers, f"missing header: {h}"
          assert "\nserver:" not in headers, "Server header not removed"

      with subtest("owner setup on the server returns a token (setupPat)"):
          setup = json.dumps({
              "email": "admin@netbird.test",
              "password": "Netbird-VM-Test-Passw0rd!",
              "name": "VM Test Admin",
              "create_pat": True,
              "pat_expire_in": 1,
          })
          resp = json.loads(server.succeed(
              f"curl -sf -X POST {local}/api/setup -H 'Content-Type: application/json' -d '{setup}'"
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
              f"curl -sf -X POST {local}/api/setup-keys {auth} "
              f"-H 'Content-Type: application/json' -d '{key_req}'"
          ))["key"]

      with subtest("API through the proxy with the token"):
          users = json.loads(client.succeed(f"curl -sf {url}/api/users {auth}"))
          assert any(u["email"] == "admin@netbird.test" for u in users), users

      with subtest("plain HTTP is redirected to HTTPS"):
          out = client.succeed(
              "curl -s -o /dev/null -w '%{http_code} %{redirect_url}' http://${domain}/"
          ).strip()
          print(out)
          code, target = out.split(" ", 1)
          assert code in ("301", "302", "307", "308"), out
          assert target.startswith("https://${domain}"), out

      with subtest("a forged X-Forwarded-For from the client does not reach the server"):
          # capture the plain HTTP requests from Caddy to port 8080
          server.succeed(
              "(timeout 30 tcpdump -l -n -i any -A -s0 'tcp dst port 8080' > /tmp/upstream.txt 2>/dev/null &);"
              " sleep 2"
          )
          client.succeed(
              f"curl -sf -o /dev/null {url}/api/users {auth} -H 'X-Forwarded-For: 203.0.113.7'"
          )
          server.succeed("sleep 2; pkill -INT tcpdump || true; sleep 1")
          xff = [
              line.strip().lower()
              for line in server.succeed("cat /tmp/upstream.txt").splitlines()
              if "x-forwarded-for:" in line.lower()
          ]
          print(xff)
          assert xff, "no X-Forwarded-For seen upstream"
          assert all("203.0.113.7" not in x for x in xff), xff
          assert any(client_ip in x for x in xff), xff

      with subtest("client joins through the proxy (gRPC over h2c)"):
          client.wait_for_unit("netbird-wt0.service")
          client.succeed(f"install -m 0600 /dev/null /root/setup-key && echo '{key}' > /root/setup-key")
          client.succeed("systemctl restart netbird-wt0-login.service", timeout=180)
          client.wait_until_succeeds("netbird-wt0 status | grep -q 'Management: Connected'", timeout=120)
          client.wait_until_succeeds("netbird-wt0 status | grep -q 'Signal: Connected'", timeout=60)

      # Diagnostics only (printed, not asserted): which address does the server
      # record for the peer, and is the relay reachable through the proxy?
      with subtest("diagnostics"):
          print(client.succeed("netbird-wt0 status -d"))
          peers = json.loads(server.succeed(f"curl -sf {local}/api/peers {auth}"))
          seen = peers[0].get("connection_ip") if peers else None
          verdict = "client address" if seen == client_ip else "NOT the client address"
          print(f"DIAG connection_ip={seen} client={client_ip} proxy={proxy_ip} -> {verdict}")

      with subtest("logs: Caddy access log without credentials"):
          access_log = "/var/log/caddy/access-${domain}.log"
          proxy.succeed(f"test -s {access_log}")
          # the API token was sent through the proxy; Caddy must not log it
          proxy.fail(f"grep -qF -- '{pat}' {access_log}")
          proxy.fail(f"grep -qF -- '{key}' {access_log}")
          lines = proxy.succeed(f"wc -l < {access_log}").strip()
          entry = json.loads(proxy.succeed(f"grep '/api/users' {access_log} | tail -n1"))
          req = entry.get("request", {})
          auth_logged = req.get("headers", {}).get("Authorization")
          print(f"DIAG caddy access log: {lines} lines, remote_ip={req.get('remote_ip')},"
                f" client_ip={req.get('client_ip')}, Authorization={auth_logged}")
    '';
}
