# Security policy

Please do not report security problems in public issues.

Supported: the latest release and the latest commit on `main`.

Use GitHub's private vulnerability reporting instead: open the **Security** tab
of this repository and choose **Report a vulnerability**. I will answer as soon
as I can and coordinate a fix and its disclosure with you.

Problems in NetBird itself (`netbird-server`, clients, dashboard) belong to the
NetBird project: https://github.com/netbirdio/netbird/security

## Known limitations

These are documented and accepted, not vulnerabilities; details and the test
for each control are in [docs/security-review.md](docs/security-review.md).

- **Password hashing**: the embedded Dex accepts only bcrypt for local users;
  Argon2id would follow current recommendations (for example
  [BSI TR-02102-1](https://www.bsi.bund.de/dok/TR-02102-en)). Tracked in
  [ROADMAP.md](ROADMAP.md) as an upstream topic.
- **Login attempts are not rate limited** by the module or the Caddy part.
  Use MFA (`netbird-server-admin mfa enable`) or an identity provider with a
  lockout.
- **The `Default` access policy** of NetBird lets every peer reach every other
  peer; restrict it in the dashboard.
