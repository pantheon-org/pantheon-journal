#!/usr/bin/env bash
# Fails unless every place that names the Rust toolchain agrees with
# rust-toolchain.toml, the single source of truth. Its channel must be one
# patch release, X.Y.Z: a two-part channel or a name such as stable lets rustup
# install another release than the one pinned below, so it fails before any
# comparison. The places compared with it:
#   - .mise.toml                      rust = { version = "X.Y.Z", ... }
#     (mise.toml when the repository has not adopted the split; .mise.toml wins)
#   - .github/workflows/ci-rust.yml   rustup toolchain install / default X.Y.Z
#   - .github/workflows/ci-testing.yml   the same two lines, when options.workflowLayout merges
#                                     the testing recipe; each of the two that exists is read,
#                                     and at least one must
#   - .github/workflows/scan-cargo-deny.yml  the same two lines
#   - Cargo.toml                      rust-version = "X.Y" (the major.minor of X.Y.Z)
# Run it from anywhere inside the repository: bash .github/scripts/check-toolchain-version.sh
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

channel=$(sed -nE 's/^channel *= *"([^"]+)".*/\1/p' rust-toolchain.toml | head -n 1)
if [[ -z "$channel" ]]; then
  echo "error: no channel found in rust-toolchain.toml" >&2
  exit 1
fi
if [[ ! "$channel" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: the channel in rust-toolchain.toml must be X.Y.Z, found '$channel'" >&2
  exit 1
fi

failures=0
expect() { # label, found, wanted
  if [[ "$2" != "$3" ]]; then
    echo "mismatch: $1 has '$2', rust-toolchain.toml has '$3'" >&2
    failures=$((failures + 1))
  fi
}

mise_file=.mise.toml
if [[ ! -f "$mise_file" ]]; then
  mise_file=mise.toml
fi
if [[ ! -f "$mise_file" ]]; then
  echo "error: no .mise.toml or mise.toml found" >&2
  exit 1
fi
mise=$(sed -nE 's/^rust *=.*version *= *"([^"]+)".*/\1/p' "$mise_file" | head -n 1)
expect "$mise_file" "$mise" "$channel"

workflows=""
for candidate in .github/workflows/ci-rust.yml .github/workflows/ci-testing.yml; do
  if [[ -f "$candidate" ]]; then
    workflows="$workflows $candidate"
  fi
done
if [[ -z "$workflows" ]]; then
  echo "mismatch: neither .github/workflows/ci-rust.yml nor .github/workflows/ci-testing.yml exists" >&2
  failures=$((failures + 1))
fi

for workflow in $workflows .github/workflows/scan-cargo-deny.yml; do
  versions=$(sed -nE 's/^ *rustup (toolchain install|default) ([^ ]+).*/\2/p' "$workflow")
  if [[ -z "$versions" ]]; then
    echo "mismatch: $workflow names no toolchain version" >&2
    failures=$((failures + 1))
    continue
  fi
  while IFS= read -r version; do
    expect "$workflow" "$version" "$channel"
  done <<<"$versions"
done

msrv=$(sed -nE 's/^rust-version *= *"([^"]+)".*/\1/p' Cargo.toml | head -n 1)
expect "Cargo.toml rust-version" "$msrv" "${channel%.*}"

if ((failures > 0)); then
  echo "error: $failures toolchain version mismatch(es); change them together" >&2
  exit 1
fi
echo "ok: toolchain $channel is used everywhere (rust-version ${channel%.*})"
