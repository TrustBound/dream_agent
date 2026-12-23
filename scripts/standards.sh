#!/bin/sh
set -eu
branch=${BRANCH:-$(git branch --show-current)}
set -- check --all --exceptions --numbers --branch="$branch"
if [ "${GITHUB_EVENT_NAME:-}" = pull_request ]; then
  # A release-only development pin is valid only against the actual target.
  test "$(git rev-parse --verify "refs/remotes/origin/$GITHUB_BASE_REF")" = "$BASE"
  set -- "$@" --pull-request=build/pull_request.json --base="origin/$GITHUB_BASE_REF"
elif [ -n "${PULL_REQUEST:-}" ]; then
  set -- "$@" --pull-request="$PULL_REQUEST" --base="${BASE:?Set BASE to the target branch}"
elif [ -n "${BASE:-}" ] && [ "$BASE" != 0000000000000000000000000000000000000000 ]; then
  set -- "$@" --base="$BASE"
elif [ "$branch" != main ]; then
  set -- "$@" --base=origin/main
fi
gleam run -m our_standards -- "$@" --save-result=build/standards.sarif
# A recorded or inherited violation must not be mistaken for a clean run.
jq -e 'all(.runs[]; .results == [] and .properties.oldProblems == [] and .properties.recorded == [])' build/standards.sarif
