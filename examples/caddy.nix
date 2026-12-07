# Complete example: NetBird combined server, dashboard and Caddy on one host.
# Checked by the tests (tests/eval.nix, tests/default.nix -A caddy), so it
# stays in sync with the module.
#
# Import the module first (see README.md), then this file or your copy of it.
# The three secret files must exist on the host, for example with sops-nix:
#   sops.secrets."netbird/auth-secret" = { };     # any string
#   sops.secrets."netbird/store-key" = { };       # openssl rand -base64 32
#   sops.secrets."netbird/cookie-key" = { };      # openssl rand -base64 32
# and then secretFiles."server.authSecret" = config.sops.secrets."netbird/auth-secret".path;
#
# Before the first login, create the owner on the server itself (Caddy answers
# /api/setup with 403), see docs/getting-started.md.
# License: MIT
{
  services.netbird.combined = {
    enable = true;
    domain = "netbird.example.com";
    secretFiles = {
      "server.authSecret" = "/run/secrets/netbird/auth-secret";
      "server.store.encryptionKey" = "/run/secrets/netbird/store-key";
      "server.auth.sessionCookieEncryptionKey" = "/run/secrets/netbird/cookie-key";
    };
    settings.server.disableAnonymousMetrics = true;
    # reverseProxy.trustedPeers defaults to localhost, which fits Caddy on this host

    # Caddy virtual host for the domain: TLS through ACME, routes for gRPC,
    # relay, API and IdP, the dashboard, security headers, /api/setup blocked
    caddy.enable = true;
  };

  # 8080 stays closed: only Caddy (on this host) talks to it
  networking.firewall = {
    allowedTCPPorts = [
      80
      443
    ];
    allowedUDPPorts = [ 3478 ]; # STUN
  };
}
