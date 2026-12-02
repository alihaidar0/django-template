#!/usr/bin/env bash
# =============================================================
#  prepare-updates.sh — make the template's updates that Dependabot cannot
#
#  Run by the weekly Template upkeep workflow (template repository only), so the
#  template never needs a script run by hand. Each update is made by the same
#  script a person would run and committed to its own branch:
#
#    deps/node-<x.y.z>   the newest Node.js LTS for the git hooks
#                        (.github/scripts/check-node-pin.sh --update)
#    deps/python-<X.Y>   the Python minor the django-devcontainer image moved
#                        to, once Django lists it (scripts/set-python.sh)
#
#  The commit is made through the GitHub API (createCommitOnBranch): GitHub
#  signs it, and no git credentials are stored on the runner. No pull request
#  is opened: one opened with the workflow's token would never start CI, so
#  "CI passed" could not report. The owner opens it from the printed link.
#  A branch that already exists is left as it is (it waits for its pull
#  request). Workflow files are never touched: the token may not change them.
#
#  Output: one Markdown line per ready branch on stdout, and the same lines
#  as the multi-line step output `links` when GITHUB_OUTPUT is set.
#  Env: GH_TOKEN (contents: write), GH_REPO (owner/repo), BASE_SHA (the develop
#  commit the branches start from). Run from the repository root; needs curl,
#  jq, git, gh and python3 (runners have them).
# =============================================================
set -euo pipefail

: "${GH_TOKEN:?}" "${GH_REPO:?}" "${BASE_SHA:?}"
image_base="${IMAGE_REPO_RAW:-https://raw.githubusercontent.com/alihaidar0/django-devcontainer/main}"
links=""

# Commit the working tree's modified files to a new branch <name> from BASE_SHA,
# then record the link that opens its pull request. Resets the working tree.
publish() { # branch, commit subject, commit body, description
  local branch="$1" subject="$2" body="$3" what="$4" link work path
  local -a paths
  link="https://github.com/${GH_REPO}/compare/develop...${branch}?expand=1"

  if gh api "repos/${GH_REPO}/branches/${branch}" --silent 2>/dev/null; then
    echo "Branch ${branch} already exists: it waits for its pull request." >&2
  else
    mapfile -t paths < <(git diff --name-only --diff-filter=M)
    [ "${#paths[@]}" -gt 0 ] || { echo "::error::${what}: nothing changed."; exit 1; }
    # File contents go through files, never through arguments: a large file
    # (the README) would exceed the argument size limit.
    work="$(mktemp -d)"
    for path in "${paths[@]}"; do
      base64 -w0 "${path}" > "${work}/contents"
      jq -n --arg path "${path}" --rawfile contents "${work}/contents" \
        '{path: $path, contents: $contents}' >> "${work}/additions.jsonl"
    done
    [ "$(jq -s length "${work}/additions.jsonl")" -eq "${#paths[@]}" ] \
      || { echo "::error::${what}: could not encode every changed file."; exit 1; }

    gh api --method POST "repos/${GH_REPO}/git/refs" \
      -f ref="refs/heads/${branch}" -f sha="${BASE_SHA}" --silent
    # shellcheck disable=SC2016  # $input is a GraphQL variable, not a shell one
    if ! jq -n --arg repo "${GH_REPO}" --arg branch "${branch}" --arg head "${BASE_SHA}" \
        --arg headline "${subject}" --arg body "${body}" --slurpfile additions "${work}/additions.jsonl" '{
          query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
          variables: { input: {
            branch: { repositoryNameWithOwner: $repo, branchName: $branch },
            message: { headline: $headline, body: $body },
            fileChanges: { additions: $additions },
            expectedHeadOid: $head } } }' \
        | gh api graphql --input - --silent; then
      # Never leave an empty branch behind: next week's run would skip it.
      gh api --method DELETE "repos/${GH_REPO}/git/refs/heads/${branch}" --silent || true
      echo "::error::Could not commit ${what} to ${branch}."
      exit 1
    fi
    rm -rf "${work}"
    echo "Created ${branch}: ${subject}" >&2
  fi

  links+="- ${what}: [open the pull request from \`${branch}\`](${link})"$'\n'
  git checkout -- .
}

# ── Node.js for the git hooks ────────────────────────────────
bash .github/scripts/check-node-pin.sh --update >&2
if ! git diff --quiet; then
  node="$(grep -oE '^[[:space:]]+node:[[:space:]]*[0-9]+\.[0-9]+\.[0-9]+' .pre-commit-config.yaml | grep -oE '[0-9.]+$')"
  publish "deps/node-${node}" \
    "chore(deps): run the git hooks on Node.js ${node}" \
    "The newest Node.js LTS release, pinned under default_language_version for the cspell and markdownlint hooks." \
    "Node.js ${node} for the git hooks"
fi

# ── Python minor: follow the dev image once Django lists it ──
image_py="$(curl -fsSL --retry 3 "${image_base}/docker/Dockerfile.dev" \
  | grep -oE '^FROM python:[0-9]+\.[0-9]+' | head -1 | cut -d: -f2 || true)"
prod_py="$(grep -oE '^FROM python:[0-9]+\.[0-9]+' docker/Dockerfile.prod | head -1 | cut -d: -f2 || true)"
if [ -z "${image_py}" ]; then
  echo "::warning::Could not read the dev image's Python minor; the Python move was not checked."
elif [ "${image_py}" != "${prod_py}" ] \
  && [ "$(printf '%s\n' "${prod_py}" "${image_py}" | sort -V | tail -1)" = "${image_py}" ]; then
  # set-python.sh refuses a minor Django does not list and then changes nothing.
  if bash scripts/set-python.sh "${image_py}" >&2; then
    publish "deps/python-${image_py}" \
      "build(deps): move the production image to Python ${image_py}" \
      "The dev image runs Python ${image_py} and Django lists it. Made with scripts/set-python.sh: the python base image of docker/Dockerfile.prod (newest patch, digest) and the README badge; CI reads the minor from Dockerfile.prod." \
      "Python ${image_py} for the production image"
  else
    echo "::warning::The dev image runs Python ${image_py} but the production image stays on ${prod_py} until Django lists ${image_py}."
    git checkout -- .
  fi
fi

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  { echo "links<<LINKS_EOF"; printf '%s' "${links}"; echo "LINKS_EOF"; } >> "${GITHUB_OUTPUT}"
fi
printf '%s' "${links}"
