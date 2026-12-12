#!/usr/bin/env bash
# Run all checks of this repository and print a summary.
#
# Usage, from the repository root:
#   bash tests/run.sh                 # everything
#   bash tests/run.sh eval vm-proxy   # selected checks
# Checks: format eval render caddy vm vm-proxy vm-postgres vm-guide
#
# Needs Nix with the experimental features nix-command and flakes; the VM tests
# need KVM. nixpkgs comes from flake.lock. Logs go to $LOGDIR (default
# ~/netbird-test-logs/<time>), outside the repository.
# License: MIT
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
flake="path:$PWD"
all=(format eval render caddy vm vm-proxy vm-postgres vm-guide)
if [ "$#" -gt 0 ]; then checks=("$@"); else checks=("${all[@]}"); fi

logdir="${LOGDIR:-$HOME/netbird-test-logs/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$logdir"
summary="$logdir/summary.txt"
system=$(nix eval --raw --impure --expr builtins.currentSystem)
failed=0

say() { printf '%s\n' "$*" | tee -a "$summary"; }

say "== nixos-netbird-combined checks, $(date -Is)"
say "host:     $(hostname), $system"
say "commit:   $(git rev-parse --short HEAD 2>/dev/null || echo none), changed files: $(git status --short 2>/dev/null | wc -l)"
say "nixpkgs:  $(nix eval --raw --impure --expr "(builtins.getFlake \"$flake\").inputs.nixpkgs.rev" 2>/dev/null | cut -c1-12)"
say "netbird:  $(nix eval --raw --impure --expr "(builtins.getFlake \"$flake\").inputs.nixpkgs.legacyPackages.$system.netbird-combined.version" 2>/dev/null)"
say "logs:     $logdir"
say ""

for c in "${checks[@]}"; do
  log="$logdir/$c.log"
  printf 'running %-12s ... ' "$c"
  start=$(date +%s)
  if [ "$c" = format ]; then
    # nixfmt from the pinned nixpkgs; differences are written to the log
    rc=0
    for f in flake.nix modules/*.nix tests/*.nix examples/*.nix; do
      if ! nix shell --inputs-from "$flake" nixpkgs#nixfmt -c nixfmt - < "$f" > "$logdir/fmt.tmp" 2>> "$log"; then
        echo "nixfmt failed on $f" >> "$log"; rc=1; continue
      fi
      diff -u "$f" "$logdir/fmt.tmp" >> "$log" || rc=1
    done
    rm -f "$logdir/fmt.tmp"
  else
    nix build "$flake#checks.$system.$c" -L --no-link > "$log" 2>&1
    rc=$?
  fi
  dur=$(( $(date +%s) - start ))

  extra=""
  case "$c" in
    vm*)
      n=$(grep -cE 'subtest: .*, in [0-9.]+ seconds\)' "$log")
      if [ "$n" -eq 0 ] && [ "$rc" -eq 0 ]; then
        # nothing ran: the same derivation was already built successfully
        extra=", cached"
      else
        extra=", $n subtests passed"
      fi
      ;;
    render)
      n=$(grep -cE 'ok: [a-z]+ (accepted|refused)' "$log")
      if [ "$n" -eq 0 ] && [ "$rc" -eq 0 ]; then extra=", cached"; else extra=", $n cases"; fi
      ;;
  esac

  if [ "$rc" -eq 0 ]; then
    echo "PASS (${dur}s$extra)"
    echo "PASS  $c (${dur}s$extra)" >> "$summary"
  else
    echo "FAIL (${dur}s$extra)"
    echo "FAIL  $c (${dur}s$extra)" >> "$summary"
    failed=$((failed + 1))
  fi
done

say ""
# diagnostics printed by the VM tests (no secrets, only addresses and counts)
if grep -h 'DIAG' "$logdir"/vm*.log > /dev/null 2>&1; then
  say "== diagnostics"
  grep -h 'DIAG' "$logdir"/vm*.log | sed 's/^.*DIAG/DIAG/' | sort -u | tee -a "$summary"
  say ""
fi

# details of failed checks: the last lines of each log
for c in "${checks[@]}"; do
  if grep -q "^FAIL  $c " "$summary"; then
    say "== $c: last 40 lines of $logdir/$c.log"
    tail -n 40 "$logdir/$c.log" | tee -a "$summary"
    say ""
  fi
done

say "== result: $(( ${#checks[@]} - failed ))/${#checks[@]} passed"
[ "$failed" -eq 0 ]
