#!/usr/bin/env bash
# =============================================================
#  check-upstream.sh — upstream changes that no Dependabot ecosystem reports
#
#  Run by the weekly Template upkeep workflow (template repository only). Each
#  probe asks the real upstream state, so the run turns red, and opens its
#  issue, the week a change is due instead of whenever someone remembers:
#
#    runner image     every workflow runs on an explicit ubuntu-NN.NN image:
#                     is it still the one GitHub serves as ubuntu-latest?
#    runner labels    .github/actionlint.yaml lists the ubuntu-26.04 labels only
#                     because the pinned actionlint (the git hook's rev) does
#                     not know them: does it know them now?
#    self-repository  .github/zizmor.yml disables that audit only because the
#                     pinned actionlint rejects GitHub's `uses: $/…` syntax:
#                     does it accept it now?
#    Django cap       the commented uv block of dependabot.yml ignores newer
#                     Django releases, and init-django.sh hints an older one,
#                     only because the newest django-celery-beat caps Django:
#                     does it still?
#
#  A probe whose workaround is already gone is skipped; a probe that cannot
#  reach its data source warns and is skipped. Exit 1 when something is due.
#  Run from the repository root; needs curl, jq, git and uv/uvx.
# =============================================================
set -euo pipefail

status=0
due() { echo "::error title=Upstream moved::$*"; status=1; }
warn() { echo "::warning title=Upstream check skipped::$*"; }

# ── Runner image ─────────────────────────────────────────────
used="$(grep -rhoE 'ubuntu-[0-9]+\.[0-9]+' .github/workflows | sort -uV | tail -1 || true)"
if readme="$(curl -fsSL --retry 3 https://raw.githubusercontent.com/actions/runner-images/main/README.md)"; then
  # The README's image table names the image as "`ubuntu-latest` or `ubuntu-NN.NN`".
  # shellcheck disable=SC2016  # literal backticks of the Markdown
  latest="$(grep -oE '`ubuntu-latest` or `ubuntu-[0-9]+\.[0-9]+`' <<< "${readme}" | grep -oE 'ubuntu-[0-9]+\.[0-9]+' | head -1 || true)"
  if [ -z "${latest}" ]; then
    warn "Could not read which image ubuntu-latest is from the actions/runner-images README."
  elif [ "${latest}" != "${used}" ]; then
    due "GitHub serves ${latest} as ubuntu-latest but the workflows run on ${used}: move every runs-on (and the runner list in docker.yml) to ${latest} and ${latest}-arm."
  else
    echo "Runner image: ${used} is GitHub's ubuntu-latest."
  fi
else
  warn "Could not read the actions/runner-images README."
fi

# ── actionlint: runner labels and the self-repository syntax ─
labels="$(sed -n '/^self-hosted-runner:/,/^[^[:space:]#]/p' .github/actionlint.yaml 2>/dev/null \
  | grep -oE '^[[:space:]]+-[[:space:]]*[A-Za-z0-9._-]+' | grep -oE '[A-Za-z0-9._-]+$' || true)"
self_repo_disabled=false
grep -qE '^[[:space:]]+self-repository:' .github/zizmor.yml 2>/dev/null && self_repo_disabled=true

if [ -n "${labels}" ] || "${self_repo_disabled}"; then
  version="$(grep -A1 -F 'repo: https://github.com/Mateusz-Grzelinski/actionlint-py' .pre-commit-config.yaml \
    | grep -oE 'rev:[[:space:]]*v?[0-9.]+' | grep -oE '[0-9][0-9.]*' | head -1 || true)"
  probe="$(mktemp -d)"
  trap 'rm -rf "${probe}"' EXIT
  mkdir -p "${probe}/.github/workflows"
  git -C "${probe}" init -q
  echo '{}' > "${probe}/empty.yaml"
  {
    echo "on: workflow_call"
    echo "jobs:"
    while IFS= read -r label; do
      printf '  job-%s:\n    runs-on: %s\n    steps:\n      - run: "true"\n' "${label//./-}" "${label}"
    done <<< "${labels:-ubuntu-latest}"
  } > "${probe}/.github/workflows/called.yml"
  # shellcheck disable=SC2016  # the literal GitHub syntax `$/`
  printf 'on: push\njobs:\n  call:\n    uses: $/.github/workflows/called.yml\n' > "${probe}/.github/workflows/caller.yml"

  rc=0
  out="$(cd "${probe}" && uvx --quiet --from "actionlint-py==${version}" \
    actionlint -config-file empty.yaml -shellcheck= -pyflakes= -no-color -oneline 2>&1)" || rc=$?
  if [ -z "${version}" ] || [ "${rc}" -gt 1 ]; then
    warn "Could not run actionlint ${version:-<no hook rev>} for the probes (exit ${rc}): ${out}"
  else
    if [ -n "${labels}" ]; then
      if grep -q '\[runner-label\]' <<< "${out}"; then
        echo "Runner labels: actionlint ${version} still needs them in .github/actionlint.yaml."
      else
        due "actionlint ${version} knows $(echo "${labels}" | paste -sd' ' -): delete the self-hosted-runner block from .github/actionlint.yaml (the file itself if nothing else is left), and its mention in the docs."
      fi
    fi
    if "${self_repo_disabled}"; then
      if grep -q 'caller.yml.*\[workflow-call\]' <<< "${out}"; then
        echo "Self-repository syntax: actionlint ${version} still rejects \`uses: \$/…\`."
      else
        due "actionlint ${version} accepts \`uses: \$/…\`: switch \`uses: ./.github/workflows/lint.yml\` in ci.yml to \`uses: \$/.github/workflows/lint.yml\` and delete the self-repository rule from .github/zizmor.yml."
      fi
    fi
  fi
fi

# ── Django cap of django-celery-beat ─────────────────────────
floor="$(grep -A1 -E '^[[:space:]]*#?[[:space:]]*-[[:space:]]*dependency-name:[[:space:]]*"django"' .github/dependabot.yml \
  | grep -oE '">=[0-9]+\.[0-9]+"' | grep -oE '[0-9]+\.[0-9]+' | head -1 || true)"
if [ -n "${floor}" ]; then
  python="$(grep -oE '^FROM python:[0-9]+\.[0-9]+' docker/Dockerfile.prod | head -1 | cut -d: -f2)"
  if beat="$(curl -fsSL --retry 3 https://pypi.org/pypi/django-celery-beat/json | jq -r .info.version)"; then
    rc=0
    out="$(printf 'django>=%s\ndjango-celery-beat==%s\n' "${floor}" "${beat}" \
      | uv pip compile - --python-version "${python}" --no-header --quiet 2>&1)" || rc=$?
    if [ "${rc}" -eq 0 ]; then
      due "django-celery-beat ${beat} supports Django ${floor}+: delete the django ignore (versions >=${floor}) from the commented uv block of .github/dependabot.yml, and raise the 'django>=…' hint and its comment in scripts/init-django.sh."
    elif grep -q 'No solution found' <<< "${out}"; then
      echo "Django cap: django-celery-beat ${beat} still requires Django below ${floor}."
    else
      warn "Could not resolve Django ${floor}+ with django-celery-beat ${beat}: ${out}"
    fi
  else
    warn "Could not read django-celery-beat from PyPI."
  fi
fi

exit "${status}"
