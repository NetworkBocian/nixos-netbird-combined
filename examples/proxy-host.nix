# Example: Caddy and the dashboard on a separate proxy host (10.0.0.2),
# netbird-server on another host (10.0.0.3). Checked by tests/eval.nix.
#
# This file is the proxy host. On the server host:
#   services.netbird.combined = {
#     enable = true;
#     domain = "netbird.example.com";
#     secretFiles = { ... };            # as in examples/caddy.nix
#     proxyAddresses = [ "10.0.0.2/32" ]; # opens 8080 for the proxy only and
#                                         # trusts its X-Forwarded-For
#     openFirewall = true;                # STUN (UDP 3478)
#   };
# Clients send STUN (UDP 3478) to the host of the domain, which is this proxy
# host: forward UDP 3478 from here to the server (for example with a NAT rule).
# License: MIT
{
  services.netbird.combined = {
    # the server does not run here, only the Caddy part of the module
    domain = "netbird.example.com";
    caddy = {
      enable = true;
      backend = "10.0.0.3:8080";
    };
  };

  networking.firewall.allowedTCPPorts = [
    80
    443
  ];
}
