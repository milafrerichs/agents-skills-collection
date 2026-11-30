#!/usr/bin/env bash
# implementer-stop-hook — early gate check when factory-implementer finishes.
#
# Wired as a Stop hook in factory-implementer's frontmatter (Claude Code runs
# it as SubagentStop). Plugin agents cannot carry hooks, so the software-factory
# plugin wires it as a SubagentStop hook instead; the agent_type check below
# keeps it from acting on other subagents. Reads the hook event on stdin, finds the WORKTREE,
# RUN_DIR and BASE lines at the top of the implementer's brief, and runs
# `gate.sh check` with its reports in RUN_DIR/hook/ — never RUN_DIR/gate.json,
# which belongs to the lead.
#
# Exit 2 with the hard failures on stderr sends them back to the implementer
# once. Anything else exits 0: no brief header, a second stop, a missing
# worktree, or a gate environment error. This is a nudge; the lead's gate run
# is what decides.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
event=$(cat)
[ "$(jq -r '.stop_hook_active // false' <<<"$event" 2>/dev/null)" = true ] && exit 0
agent_type=$(jq -r '.agent_type // empty' <<<"$event" 2>/dev/null)
case "$agent_type" in ""|factory-implementer|*:factory-implementer) ;; *) exit 0 ;; esac

transcript=$(jq -r '.agent_transcript_path // empty' <<<"$event" 2>/dev/null)
transcript=${transcript/#\~/$HOME}
[ -n "$transcript" ] && [ -f "$transcript" ] || exit 0

# The brief is the first user message; tool results are user messages too, so
# keep only plain text and take the first match of each header line.
brief=$(jq -r 'select(.type == "user") | .message.content
  | if type == "string" then . else (map(select(.type == "text") | .text) | join("\n")) end' \
  "$transcript" 2>/dev/null)
field() { printf '%s\n' "$brief" | sed -n "s/^$1:[[:space:]]*//p" | head -n 1; }
WORKTREE=$(field WORKTREE)
RUN_DIR=$(field RUN_DIR)
BASE=$(field BASE)
[ -n "$WORKTREE" ] && [ -n "$RUN_DIR" ] && [ -n "$BASE" ] || exit 0
[ -d "$WORKTREE" ] && [ -d "$RUN_DIR" ] || exit 0

GATE="$(cd "$(dirname "$0")" && pwd)/gate.sh"
[ -x "$GATE" ] || exit 0
HOOK_DIR="$RUN_DIR/hook"

(cd "$WORKTREE" && FACTORY_BASE="$BASE" FACTORY_RUN_DIR="$HOOK_DIR" "$GATE" check >/dev/null 2>&1)
rc=$?
[ "$rc" -eq 1 ] || exit 0

hard=$(jq -r '.hard_failures | join(", ")' "$HOOK_DIR/gate.json" 2>/dev/null)
sha=$(jq -r '.head_sha // "HEAD"' "$HOOK_DIR/gate.json" 2>/dev/null)
{
  echo "The verification gate will fail on ${sha:0:7}: ${hard:-unknown failure}."
  echo "Fix it before you return, or return STUCK with what you tried."
  echo "Do not weaken a test or a check to get past it. This is a preview; the lead's gate run decides."
  if printf '%s' "$hard" | grep -q verify_failed && [ -f "$HOOK_DIR/verify.log" ]; then
    echo
    echo "Last 40 lines of the verify output:"
    tail -n 40 "$HOOK_DIR/verify.log"
  fi
} >&2
exit 2
