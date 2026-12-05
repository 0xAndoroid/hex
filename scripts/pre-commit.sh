#!/usr/bin/env bash
# Replaces the global pre-commit hook's Clippy step (scripts/pre-commit-config.toml) with the
# lint upstream's CI enforces (.github/workflows/compile.yml): stable Clippy on the hex binary.
set -euo pipefail
git diff --cached --quiet -- '*.rs' '*.toml' Cargo.lock && exit 0
exec cargo +stable clippy --locked --bin hex -- -D warnings
