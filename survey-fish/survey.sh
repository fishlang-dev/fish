#!/bin/sh
# The survey-fish action's step: survey the base commit and the head, write the comparison as
# Markdown to the job summary, and keep one comment per project path on the pull request.
set -eu

fail() { printf '::error::survey-fish: %s\n' "$*" >&2; exit 1; }

fishc="${FISHC:-fishc}"
path="${INPUT_PATH:-.}"
base="${INPUT_BASE:-}"
command -v "$fishc" >/dev/null || fail "fishc isn't on PATH; run fishlang-dev/fish/setup-fish first"
[ -n "$base" ] || fail "no base commit to compare with; run on pull_request events or give the base input"

work="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/survey-fish-$$"
rm -rf "$work"
mkdir -p "$work"
report="$work/report.md"
marker="<!-- fishc-survey $path -->"

# A shallow checkout lacks the base commit; it is fetched alone.
git cat-file -e "$base^{commit}" 2>/dev/null || git fetch -q --no-tags --depth=1 origin "$base"
git worktree add -q --detach "$work/base" "$base"
trap 'git worktree remove --force "$work/base" 2>/dev/null || true' EXIT

printf '%s\n' "$marker" >"$report"
worse=false
if [ -d "$work/base/$path" ] && "$fishc" survey "$work/base/$path" --json >"$work/base.json" 2>"$work/base.err"; then
  code=0
  "$fishc" survey "$path" --compare "$work/base.json" --format md --fail-on-worse >>"$report" 2>"$work/why" || code=$?
  case $code in
    0) ;;
    1)
      worse=true
      printf '\n**Worse than the base branch:**\n\n' >>"$report"
      sed -n 's/^fishc survey: worse than the baseline: /- /p' "$work/why" >>"$report"
      ;;
    *) cat "$work/why" >&2; fail "fishc survey couldn't compare $path with the base" ;;
  esac
else
  "$fishc" survey "$path" --format md >>"$report"
  # shellcheck disable=SC2016 # the backticks are Markdown's
  printf '\nThe base commit has no project at `%s` to survey, so nothing is compared.\n' "$path" >>"$report"
fi

[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$report" >>"$GITHUB_STEP_SUMMARY"
[ -n "${GITHUB_OUTPUT:-}" ] && printf 'worse=%s\nreport=%s\n' "$worse" "$report" >>"$GITHUB_OUTPUT"

if [ "${INPUT_COMMENT:-true}" = true ] && [ -n "${INPUT_PR:-}" ]; then
  repo="repos/$GITHUB_REPOSITORY/issues"
  id=$(gh api --paginate "$repo/$INPUT_PR/comments" --jq ".[] | select(.body | startswith(\"$marker\")) | .id" 2>/dev/null | head -n 1) || id=''
  if [ -n "$id" ]; then sent=$(gh api -X PATCH "$repo/comments/$id" -F "body=@$report" 2>&1 >/dev/null) || echo "::warning::survey-fish: couldn't edit the comment: $sent"
  else sent=$(gh api "$repo/$INPUT_PR/comments" -F "body=@$report" 2>&1 >/dev/null) || echo "::warning::survey-fish: couldn't comment (a fork's token can't): $sent"; fi
fi

[ "$worse" = true ] && [ "${INPUT_FAIL_ON_WORSE:-false}" = true ] && fail "the survey is worse than the base branch"
exit 0
