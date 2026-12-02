#!/usr/bin/env bash
# =============================================================
#  check-pin-drift.sh — have two pins of the same thing drifted apart?
#
#  Dependabot bumps each pin on its own, so two pins that must agree can drift
#  after a merge. Warnings only (never a failure), run by CI on every pull
#  request; each check is skipped until the project has both pins:
#
#    Python minor  the dev image in docker-compose.yml (python-X.Y.Z.R, once
#                  scripts/pin-image.sh pinned it) vs the python base image of
#                  docker/Dockerfile.prod. Dependabot follows the dev image to a
#                  new minor; the production image moves with
#                  `bash scripts/set-python.sh` once Django lists that minor.
#    ruff          the ruff-pre-commit hook rev vs ruff in uv.lock (their
#                  Dependabot pull requests arrive the same Monday: merge both).
#
#  Run from the repository root.
# =============================================================
set -euo pipefail

warn() { echo "::warning title=$1::$2"; }

# ── Python minor: dev image vs production image ──────────────
dev_py="$(grep -oE 'django-devcontainer:python-[0-9]+\.[0-9]+' docker-compose.yml | head -1 | grep -oE '[0-9]+\.[0-9]+$' || true)"
prod_py="$(grep -oE '^FROM python:[0-9]+\.[0-9]+' docker/Dockerfile.prod | head -1 | cut -d: -f2 || true)"
if [ -n "${dev_py}" ] && [ -n "${prod_py}" ] && [ "${dev_py}" != "${prod_py}" ]; then
  warn "Python minor" "The dev image runs Python ${dev_py} but docker/Dockerfile.prod uses ${prod_py}: run 'bash scripts/set-python.sh ${dev_py}' (it refuses a minor Django does not list yet)."
fi

# ── ruff: git hook vs uv.lock ────────────────────────────────
hook_ruff="$(grep -A1 -F 'repo: https://github.com/astral-sh/ruff-pre-commit' .pre-commit-config.yaml \
  | grep -oE 'rev:[[:space:]]*v?[0-9]+\.[0-9]+\.[0-9]+' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
lock_ruff=""
if [ -f uv.lock ]; then
  lock_ruff="$(awk '/^\[\[package\]\]/ { name = "" } /^name = "ruff"$/ { name = "ruff" }
    name == "ruff" && /^version = / { gsub(/"/, "", $3); print $3; exit }' uv.lock)"
fi
if [ -n "${hook_ruff}" ] && [ -n "${lock_ruff}" ] && [ "${hook_ruff}" != "${lock_ruff}" ]; then
  warn "ruff" "The ruff hook runs ${hook_ruff} but uv.lock has ruff ${lock_ruff}: merge the pending Dependabot pull request of the other one, so the hook and the editor format alike."
fi
exit 0
