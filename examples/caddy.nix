# Complete example: NetBird combined server, dashboard and Caddy on one host.
# Checked by tests/eval.nix, so it stays in sync with the module.
#
# Import the module first (see README.md), then this file or your copy of it.
# The three secret files must exist on the host, for example with sops-nix:
#   sops.secrets."netbird/auth-secret" = { };     # any string
#   sops.secrets."netbird/store-key" = { };       # openssl rand -base64 32
#   sops.secrets."netbird/cookie-key" = { };      # openssl rand -base64 32
# and then secretFiles."server.authSecret" = config.sops.secrets."netbird/auth-secret".path;
#
# Before the first login, create the owner on the server itself:
#   curl -sf -X POST http://127.0.0.1:8080/api/setup -H 'Content-Type: application/json' \
#     -d '{"email":"admin@example.com","password":"…","name":"Admin"}'
# License: MIT
{ config, ... }:

let
  domain = "netbird.example.com";
in
{
  services.netbird.combined = {
    enable = true;
    inherit domain;
    secretFiles = {
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    settings.server = {
      disableAnonymousMetrics = true;
      # reverseProxy.trustedPeers defaults to localhost, which fits Caddy on this host
    };
  };

  # Dashboard: static files only, served by Caddy below
  services.netbird.server.dashboard = {
    enable = true;
    enableNginx = false;
    managementServer = "https://${domain}";
    settings = {
      AUTH_AUTHORITY = "https://${domain}/oauth2";
      # the combined server expects the client ID "netbird-dashboard"
      AUTH_AUDIENCE = "netbird-dashboard";
      AUTH_CLIENT_ID = "netbird-dashboard";
      AUTH_SUPPORTED_SCOPES = "openid profile email groups";
      AUTH_REDIRECT_URI = "/nb-auth";
      AUTH_SILENT_REDIRECT_URI = "/nb-silent-auth";
      USE_AUTH0 = false;
    };
  };

  # Caddy terminates TLS (certificates via ACME) and forwards to port 8080
  services.caddy = {
    enable = true;
    virtualHosts.${domain}.extraConfig = ''
      # the owner setup is open until an owner exists; create the owner on the
      # server itself. A handle with a path matcher runs before the named ones below.
      handle /api/setup {
        respond 403
      }

      # gRPC (management, signal) over HTTP/2 without TLS
      @grpc header Content-Type application/grpc*
      handle @grpc {
        reverse_proxy h2c://127.0.0.1:8080
      }

      # relay, WebSocket proxy, REST API, embedded IdP
      @backend path /relay* /ws-proxy/* /api/* /oauth2/*
      handle @backend {
        reverse_proxy 127.0.0.1:8080
      }

      # everything else: dashboard
      handle {
        root * ${config.services.netbird.server.dashboard.finalDrv}
        try_files {path} {path}.html {path}index.html {path}/index.html =404
        file_server
      }
    '';
  };

  # 8080 stays closed: only Caddy (on this host) talks to it
  networking.firewall = {
    allowedTCPPorts = [
      80
      443
    ];
    allowedUDPPorts = [ 3478 ];
  };
}
