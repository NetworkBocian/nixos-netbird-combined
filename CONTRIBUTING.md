# Contributing

Thank you for helping. Issues and pull requests are welcome; see
[ROADMAP.md](ROADMAP.md) for what is planned.

## Before you open a pull request

1. Run the tests:
   ```shell
   bash tests/run.sh               # all checks with a summary (flakes; VM tests need KVM)
   nix-build tests                 # without flakes
   ```
   GitHub Actions runs the same checks on every push and pull request
   (`.github/workflows/checks.yml`); the logs of a failed check are attached
   to the run.
2. Format Nix files with `nixfmt` (RFC style, as in nixpkgs).
3. Add a test for new behavior: an evaluation case in `tests/eval.nix` for
   options and assertions, the VM test for runtime behavior.
4. Update the documentation (`modules/combined.md`, `docs/`) when options or
   behavior change. Texts are in English.

## Rules

- No secrets, host names or addresses of real systems in code, tests or docs;
  use `example.com` and documentation addresses.
- Secrets never go into the Nix store: new secret fields go through
  `secretFiles` and are rejected in `settings`.
- Please say in the pull request if you used AI tools, as the
  [nixpkgs automation/AI policy](https://github.com/NixOS/nixpkgs/blob/master/CONTRIBUTING.md#automationai-policy)
  asks for the same.

## Security problems

Do not open a public issue; see [SECURITY.md](SECURITY.md).
