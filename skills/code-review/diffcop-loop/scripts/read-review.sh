#!/usr/bin/env bash
# Read one snapshot. A successful invocation means GitHub responded, regardless of the verdict.
set -euo pipefail

repo=${1:?Usage: read-review.sh OWNER/REPO PR_NUMBER [REVIEWER_LOGIN]}
number=${2:?Missing PR number}
login=${3:-github-actions[bot]}

pr=$(gh api "repos/$repo/pulls/$number" | jq -ce '{
  url: .html_url, state, draft,
  head: .head.sha, branch: .head.ref, head_repo: .head.repo.full_name,
  base: .base.ref, base_sha: .base.sha
}')
sha=$(jq -er '.head | select(test("^[0-9a-f]{40}$"))' <<<"$pr")

# GitHub returns statuses newest first and issue comments oldest first.
status=$(gh api --paginate "repos/$repo/commits/$sha/statuses?per_page=100" |
  jq -sc '[.[][] | select(.context == "diffcop") |
    {state, description, target_url, created_at}][0]')

# Match only the opening markers. A quoted review further down can refer to any commit.
gh api --paginate "repos/$repo/issues/$number/comments?per_page=100" |
  jq -s --argjson pr "$pr" --argjson status "$status" --arg login "$login" '
    [ .[][] | select(.user.login == $login)
      | .body |= gsub("\\r\\n"; "\n")
      | select(.body | test("^<!-- diffcop:review -->\n(<!-- diffcop:run=[0-9]+ -->\n)?<!-- diffcop:head=" + $pr.head + " -->\n"))
      | {url: .html_url, updated_at, body: (.body | sub("(\n<!-- diffcop:(saved|ledger)=[A-Za-z0-9+/=]+ -->)+\\s*$"; ""))}
    ] | {pr: $pr, status: $status, review: last}'
