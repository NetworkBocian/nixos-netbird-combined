# NixOS VM test: netbird-server with a local PostgreSQL (database.createLocally).
#
# Checks that the service runs as the static user, that the main store and
# the embedded IdP use PostgreSQL instead of SQLite files, and that the data
# survives a restart.
# License: MIT
{ pkgs, lib, ... }:

let
  serverUrl = "http://server:8080";
in
{
  name = "netbird-combined-postgres";

  meta.maintainers = [ ];

  nodes.server = {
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
      database.createLocally = true;
      setupPat = true;
      settings.server = {
        exposedAddress = serverUrl;
        auth.issuer = "${serverUrl}/oauth2";
        disableAnonymousMetrics = true;
      };
      secretFiles = {
        "server.authSecret" = "/run/netbird-test/auth-secret";
        "server.store.encryptionKey" = "/run/netbird-test/store-key";
      };
      environment.NB_DISABLE_GEOLOCATION = "true"; # no internet in the VM
    };

    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
    ];
    virtualisation.memorySize = 1536;
  };

  testScript = ''
    import json

    local = "http://127.0.0.1:8080"

    def sql(db, query):
        return server.succeed(f"runuser -u postgres -- psql -d {db} -tAc \"{query}\"").strip()

    def tables(db):
        return int(sql(db, "select count(*) from information_schema.tables where table_schema = 'public'"))

    start_all()

    with subtest("server starts as the static user after PostgreSQL"):
        server.wait_for_unit("postgresql-setup.service")
        server.wait_for_unit("netbird-server.service")
        server.wait_for_open_port(8080)
        server.succeed("systemctl show -p DynamicUser netbird-server | grep -qx DynamicUser=no")
        server.succeed("systemctl show -p User netbird-server | grep -qx User=netbird-server")
        server.succeed("pgrep -u netbird-server -x netbird-server")
        print(server.succeed("systemd-analyze security netbird-server | tail -n1"))

    with subtest("databases belong to the service user"):
        for db in ["netbird-server", "netbird-server-events", "netbird-server-auth"]:
            owner = sql("postgres", f"select pg_get_userbyid(datdba) from pg_database where datname = '{db}'")
            assert owner == "netbird-server", f"{db}: owner {owner}"

    with subtest("owner setup"):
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
        auth = f"-H 'Authorization: Token {resp['personal_access_token']}'"

    with subtest("store and IdP use PostgreSQL, not SQLite"):
        for db in ["netbird-server", "netbird-server-auth"]:
            assert tables(db) > 0, f"no tables in {db}"
        print(f"DIAG tables in netbird-server-events: {tables('netbird-server-events')}")
        print(server.succeed("ls -la /var/lib/netbird-server"))
        server.fail("test -e /var/lib/netbird-server/store.db")
        server.fail("test -e /var/lib/netbird-server/idp.db")

    with subtest("admin command with the static user"):
        print(server.succeed("netbird-server-admin token create --name vm-test"))
        print(server.succeed("netbird-server-admin token list"))
        server.fail("ls -d /run/netbird-server-admin-*")

    with subtest("data survives a restart"):
        server.systemctl("restart netbird-server.service")
        server.wait_for_unit("netbird-server.service")
        server.wait_for_open_port(8080)
        users = json.loads(server.succeed(f"curl -sf {local}/api/users {auth}"))
        assert any(u["email"] == "admin@netbird.test" for u in users), users
  '';
}
