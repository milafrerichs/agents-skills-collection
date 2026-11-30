#!/usr/bin/env bash
# verification-gate — deterministic checks on a task branch.
#
#   gate.sh baseline    verify the base ref in a throwaway worktree
#   gate.sh scan        diff checks only (no verify run)
#   gate.sh check       diff checks + verify; the gate itself
#   gate.sh red-proof   run HEAD's changed tests against base source
#
# Required env:
#   FACTORY_BASE        base ref, e.g. origin/main
#   FACTORY_RUN_DIR     report directory, must be OUTSIDE the repo
# Optional env:
#   FACTORY_SETUP_CMD   default: just setup
#   FACTORY_VERIFY_CMD  default: just verify
#   FACTORY_TEST_CMD    default: just test
#   FACTORY_MAX_LINES   default: 600   (changed lines, lockfiles/snapshots excluded)
#   FACTORY_MAX_FILES   default: 25
#   FACTORY_PLAN_FILES  file listing the plan's affected paths/globs, one per line
#
# Exit: 0 = no hard failure, 1 = hard failure, 2 = usage or environment error.
# Flags never change the exit code; policy on flags lives in SKILL.md.
set -uo pipefail

die() { echo "gate: $*" >&2; exit 2; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing required tool: $1"; }

CMD=${1:-}
case "$CMD" in
  baseline|scan|check|red-proof) ;;
  *) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac

need git; need jq

BASE=${FACTORY_BASE:-}
RUN_DIR=${FACTORY_RUN_DIR:-}
SETUP_CMD=${FACTORY_SETUP_CMD:-just setup}
VERIFY_CMD=${FACTORY_VERIFY_CMD:-just verify}
TEST_CMD=${FACTORY_TEST_CMD:-just test}
MAX_LINES=${FACTORY_MAX_LINES:-600}
MAX_FILES=${FACTORY_MAX_FILES:-25}
PLAN_FILES=${FACTORY_PLAN_FILES:-}

[ -n "$BASE" ] || die "FACTORY_BASE is not set"
[ -n "$RUN_DIR" ] || die "FACTORY_RUN_DIR is not set"
TOP=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository"
cd "$TOP" || die "cannot cd to $TOP"
git rev-parse --verify --quiet "$BASE^{commit}" >/dev/null || die "base ref does not resolve: $BASE"
mkdir -p "$RUN_DIR" || die "cannot create $RUN_DIR"
RUN_DIR=$(cd "$RUN_DIR" && pwd -P)
case "$RUN_DIR/" in
  "$(pwd -P)/"*) die "FACTORY_RUN_DIR must be outside the repo (reports must never ride into the diff)" ;;
esac

HEAD_SHA=$(git rev-parse HEAD)
BASE_SHA=$(git rev-parse "$BASE^{commit}")
MERGE_BASE=$(git merge-base "$BASE" HEAD) || die "no merge base between $BASE and HEAD (shallow clone?)"

TEST_RE='(^|/)(tests?|specs?|__tests__|e2e)/|\.(test|spec)\.[A-Za-z]+$|(^|/)test_[^/]*\.py$|_test\.(go|py|rb|exs?)$|_spec\.rb$'
DOC_RE='\.(md|mdx|rst|txt)$|(^|/)docs?/'
NOISE_RE='(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock|uv\.lock|poetry\.lock|Cargo\.lock|go\.sum|Gemfile\.lock)$|\.snap$|(^|/)__snapshots__/|(^|/)(dist|build|generated)/'
DEP_RE='(^|/)(package\.json|pyproject\.toml|requirements[^/]*\.txt|go\.mod|Gemfile|Cargo\.toml|pom\.xml|build\.gradle(\.kts)?)$'
TOOLING_RE='(^|/)(vitest|jest|playwright)\.config\.[a-z]+$|(^|/)(pytest\.ini|tox\.ini|\.rspec|conftest\.py)$|(^|/)(\.eslintrc[^/]*|eslint\.config\.[a-z]+|tsconfig[^/]*\.json|\.rubocop\.yml|ruff\.toml)$'
SKIP_RE='\b(it|test|describe)\.skip\(|\b(xit|xdescribe|xtest)\(|@pytest\.mark\.(skip|xfail)|@unittest\.skip|\bt\.Skip\(|@Disabled|@Ignore'
ONLY_RE='\b(it|test|describe)\.only\(|\b(fit|fdescribe)\('
SECRET_RE='-----BEGIN [A-Z ]*PRIVATE KEY-----|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{40,}|xox[baprs]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{32,}|AIza[0-9A-Za-z_-]{35}'
SECRET_FILE_RE='(^|/)\.env(\.[^/]+)?$|\.(pem|key|p12|pfx)$'
SECRET_FILE_OK_RE='\.env\.(example|sample|template|dist)$'

# Paths that always escalate, whatever the repo's own list says: they define
# the gate, so a task that edits them is editing its own referee.
ALWAYS_PROTECTED='.factory/**
.claude/**
.github/**
Justfile
justfile
**/Justfile
**/justfile'

DEFAULT_PROTECTED='Dockerfile*
**/Dockerfile*
docker-compose*.y*ml
railway.json
**/migrations/**
db/migrate/**
**/schema.prisma
**/*.tf
.env*
**/.env*'

lines_json() { jq -R -s 'split("\n") | map(select(length > 0))'; }

# Runs "$2" via bash, logging to $RUN_DIR/$1.log. Sets RC and SECS.
run_logged() {
  local start=$SECONDS
  bash -c "$2" >"$RUN_DIR/$1.log" 2>&1
  RC=$?
  SECS=$((SECONDS - start))
}

# Echoes the changed paths matching the glob patterns given on stdin.
match_globs() {
  local specs=()
  while IFS= read -r line; do
    line=${line%%#*}
    line=$(printf '%s' "$line" | sed 's/[[:space:]]*$//')
    [ -n "$line" ] && specs+=(":(glob)$line")
  done
  [ ${#specs[@]} -eq 0 ] && return 0
  git diff --name-only "$MERGE_BASE" HEAD -- "${specs[@]}"
}

with_base_worktree() { # $1 = function to run inside the worktree
  local tmp
  tmp=$(mktemp -d) || die "mktemp failed"
  git worktree add --quiet --detach "$tmp/base" "$BASE_SHA" || die "cannot create base worktree"
  ( cd "$tmp/base" && "$1" )
  local rc=$?
  git worktree remove --force "$tmp/base" >/dev/null 2>&1
  rm -rf "$tmp"
  return $rc
}

# ---------------------------------------------------------------- baseline
do_baseline() {
  _baseline_inner() {
    run_logged baseline-setup "$SETUP_CMD"
    local setup_rc=$RC
    run_logged baseline-verify "$VERIFY_CMD"
    jq -n --arg base "$BASE" --arg sha "$BASE_SHA" --argjson setup_rc "$setup_rc" \
      --argjson rc "$RC" --argjson seconds "$SECS" --arg log "$RUN_DIR/baseline-verify.log" \
      '{base: $base, base_sha: $sha, setup_rc: $setup_rc, verify_rc: $rc, seconds: $seconds, log: $log,
        green: ($setup_rc == 0 and $rc == 0)}' >"$RUN_DIR/baseline.json"
    [ "$setup_rc" -eq 0 ] && [ "$RC" -eq 0 ]
  }
  with_base_worktree _baseline_inner
  local rc=$?
  cat "$RUN_DIR/baseline.json"
  [ $rc -eq 0 ] && exit 0 || exit 1
}

# --------------------------------------------------------------- red-proof
# with_base_worktree runs in a subshell, so RC does not survive; red-proof
# persists it through a file instead.
do_red_proof() {
  local tests
  tests=$(git diff --name-only --diff-filter=AM "$MERGE_BASE" HEAD | grep -E "$TEST_RE" || true)
  if [ -z "$tests" ]; then
    jq -n '{result: "n/a", reason: "no added or modified test files"}' | tee "$RUN_DIR/red-proof.json"
    exit 0
  fi
  _red_inner() {
    printf '%s\n' "$tests" | xargs -d '\n' git checkout --quiet "$HEAD_SHA" -- || return 3
    run_logged red-proof-setup "$SETUP_CMD"
    run_logged red-proof "$TEST_CMD"
    echo "$RC" >"$RUN_DIR/red-proof.rc"
  }
  rm -f "$RUN_DIR/red-proof.rc"
  with_base_worktree _red_inner
  [ -f "$RUN_DIR/red-proof.rc" ] || die "could not overlay HEAD's tests onto the base worktree"
  local rc result
  rc=$(cat "$RUN_DIR/red-proof.rc"); rm -f "$RUN_DIR/red-proof.rc"
  # Non-zero is the GOOD outcome: the new tests fail without the implementation.
  if [ "$rc" -ne 0 ]; then result=red; else result=not_red; fi
  jq -n --arg result "$result" --argjson test_rc "$rc" --arg log "$RUN_DIR/red-proof.log" \
    --argjson tests "$(printf '%s\n' "$tests" | lines_json)" \
    '{result: $result, test_rc: $test_rc, tests: $tests, log: $log}' | tee "$RUN_DIR/red-proof.json"
  [ "$result" = red ] && exit 0 || exit 1
}

# ------------------------------------------------------------ scan / check
do_check() {
  local run_verify=$1
  local hard=() flags=()

  local status
  status=$(git diff --name-status -M "$MERGE_BASE" HEAD)
  local changed
  changed=$(git diff --name-only "$MERGE_BASE" HEAD)
  [ -n "$changed" ] || hard+=(no_changes)

  [ -z "$(git status --porcelain)" ] || hard+=(dirty_tree)

  # Protected paths are read from the BASE ref, never from HEAD: a task must
  # not be able to shrink the list that judges it.
  local repo_protected
  repo_protected=$(git show "$BASE_SHA:.factory/protected-paths" 2>/dev/null || printf '%s\n' "$DEFAULT_PROTECTED")
  local protected
  protected=$(printf '%s\n%s\n' "$ALWAYS_PROTECTED" "$repo_protected" | match_globs | sort -u)
  [ -z "$protected" ] || flags+=(protected_paths)

  local deps
  deps=$(printf '%s\n' "$changed" | grep -E "$DEP_RE" || true)
  [ -z "$deps" ] || flags+=(dependency_change)

  local tooling
  tooling=$(printf '%s\n' "$changed" | grep -E "$TOOLING_RE" || true)
  [ -z "$tooling" ] || flags+=(tooling_config)

  local tests_deleted
  tests_deleted=$(printf '%s\n' "$status" | awk -F'\t' '$1 == "D" {print $2}' | grep -E "$TEST_RE" || true)
  [ -z "$tests_deleted" ] || flags+=(tests_deleted)

  local skipped="" focused="" secret_files="" f added
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    added=$(git diff -U0 --no-color "$MERGE_BASE" HEAD -- "$f" | grep -E '^\+[^+]|^\+$' || true)
    if printf '%s\n' "$f" | grep -Eq "$TEST_RE"; then
      printf '%s\n' "$added" | grep -Eq "$SKIP_RE" && skipped+="$f"$'\n'
      printf '%s\n' "$added" | grep -Eq "$ONLY_RE" && focused+="$f"$'\n'
    fi
    # File names only — never copy a suspected secret into the report.
    printf '%s\n' "$added" | grep -Eq -e "$SECRET_RE" && secret_files+="$f"$'\n'
    if printf '%s\n' "$f" | grep -Eq "$SECRET_FILE_RE" && ! printf '%s\n' "$f" | grep -Eq "$SECRET_FILE_OK_RE"; then
      secret_files+="$f"$'\n'
    fi
  done < <(git diff --name-only --diff-filter=AMR "$MERGE_BASE" HEAD)
  [ -z "$skipped" ] || flags+=(tests_skipped)
  [ -z "$focused" ] || hard+=(focused_tests)
  [ -z "$secret_files" ] || hard+=(secret_suspected)

  local out_of_plan=""
  if [ -n "$PLAN_FILES" ]; then
    [ -f "$PLAN_FILES" ] || die "FACTORY_PLAN_FILES does not exist: $PLAN_FILES"
    local in_plan
    in_plan=$(match_globs <"$PLAN_FILES" | sort -u)
    out_of_plan=$(comm -23 <(printf '%s\n' "$changed" | sort -u) <(printf '%s\n' "$in_plan"))
    [ -z "$out_of_plan" ] || flags+=(out_of_plan)
  fi

  local counted n_files n_lines
  counted=$(git diff --numstat "$MERGE_BASE" HEAD | while IFS=$'\t' read -r a d p; do
    printf '%s\n' "$p" | grep -Eq "$NOISE_RE" && continue
    [ "$a" = "-" ] && a=0; [ "$d" = "-" ] && d=0
    printf '%s\t%s\n' "$((a + d))" "$p"
  done)
  n_files=$(printf '%s' "$counted" | grep -c . || true)
  n_lines=$(printf '%s\n' "$counted" | awk -F'\t' '{s += $1} END {print s + 0}')
  if [ "$n_lines" -gt "$MAX_LINES" ] || [ "$n_files" -gt "$MAX_FILES" ]; then flags+=(oversized); fi

  local baseline_json=null
  if [ -f "$RUN_DIR/baseline.json" ]; then
    baseline_json=$(cat "$RUN_DIR/baseline.json")
    [ "$(jq -r '.green' <<<"$baseline_json")" = true ] || flags+=(baseline_red)
    [ "$(jq -r '.base_sha' <<<"$baseline_json")" = "$MERGE_BASE" ] || flags+=(baseline_stale)
  else
    flags+=(no_baseline)
  fi

  local verify_json=null
  if [ "$run_verify" = yes ]; then
    run_logged verify "$VERIFY_CMD"
    [ "$RC" -eq 0 ] || hard+=(verify_failed)
    # The suite itself must not leave tracked changes or new files behind.
    [ -z "$(git status --porcelain)" ] || { printf '%s\n' "${hard[@]:-}" | grep -qx dirty_tree || hard+=(verify_dirtied_tree); }
    verify_json=$(jq -n --arg cmd "$VERIFY_CMD" --argjson rc "$RC" --argjson seconds "$SECS" \
      --arg log "$RUN_DIR/verify.log" '{cmd: $cmd, rc: $rc, seconds: $seconds, log: $log}')
  fi

  local tier=1
  if [ -n "$protected" ] || [ -n "$deps" ]; then
    tier=2
  elif [ -n "$changed" ] && ! printf '%s\n' "$changed" | grep -Evq "$DOC_RE|$TEST_RE"; then
    tier=0
  fi

  local verdict=pass
  [ ${#hard[@]} -eq 0 ] || verdict=fail

  jq -n \
    --arg verdict "$verdict" --arg mode "$CMD" --arg head "$HEAD_SHA" --arg base "$BASE" \
    --arg merge_base "$MERGE_BASE" --argjson tier "$tier" \
    --argjson hard "$(printf '%s\n' "${hard[@]:-}" | lines_json)" \
    --argjson flags "$(printf '%s\n' "${flags[@]:-}" | lines_json)" \
    --argjson verify "$verify_json" --argjson baseline "$baseline_json" \
    --argjson n_files "$n_files" --argjson n_lines "$n_lines" \
    --argjson max_files "$MAX_FILES" --argjson max_lines "$MAX_LINES" \
    --argjson changed "$(printf '%s\n' "$changed" | lines_json)" \
    --argjson protected "$(printf '%s\n' "$protected" | lines_json)" \
    --argjson deps "$(printf '%s\n' "$deps" | lines_json)" \
    --argjson tooling "$(printf '%s\n' "$tooling" | lines_json)" \
    --argjson tests_deleted "$(printf '%s\n' "$tests_deleted" | lines_json)" \
    --argjson skipped "$(printf '%s' "$skipped" | lines_json)" \
    --argjson focused "$(printf '%s' "$focused" | lines_json)" \
    --argjson secret_files "$(printf '%s' "$secret_files" | sort -u | lines_json)" \
    --argjson out_of_plan "$(printf '%s\n' "$out_of_plan" | lines_json)" \
    '{verdict: $verdict, mode: $mode, head_sha: $head, base: $base, merge_base: $merge_base,
      observed_tier: $tier, hard_failures: $hard, flags: $flags,
      verify: $verify, baseline: $baseline,
      size: {files: $n_files, lines: $n_lines, max_files: $max_files, max_lines: $max_lines},
      changed: $changed,
      detail: {protected_paths: $protected, dependency_change: $deps, tooling_config: $tooling,
               tests_deleted: $tests_deleted, tests_skipped: $skipped, focused_tests: $focused,
               secret_suspected: $secret_files, out_of_plan: $out_of_plan}}' \
    | tee "$RUN_DIR/gate.json"

  [ "$verdict" = pass ] && exit 0 || exit 1
}

case "$CMD" in
  baseline)  do_baseline ;;
  red-proof) do_red_proof ;;
  scan)      do_check no ;;
  check)     do_check yes ;;
esac
