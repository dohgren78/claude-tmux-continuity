#!/usr/bin/env bash
# Respawn a tmux Claude session in place, ADDING launch flags it does not have.
#
# The snapshot/restore pair PRESERVES flags that are already on a running process.
# It cannot invent one. A session launched without --dangerously-skip-permissions
# therefore stays downgraded no matter how often it is reloaded — this script is how
# such a session gets the flag the first time. Afterwards snapshot/restore carry it.
#
#   tmux-claude-respawn.sh <tmux-session>            add --dangerously-skip-permissions
#   tmux-claude-respawn.sh <tmux-session> --no-dsp   respawn with no added flags
#   tmux-claude-respawn.sh --list                    live sessions + whether each has it
#
# Uses `respawn-pane -k`, which replaces the pane's process WITHOUT closing the pane.
# That matters: these panes run `exec claude` with no shell behind them, so a plain
# Ctrl-D would take the pane — and, if it is the last one, the window — with it.
#
# NEVER respawn a busy session; the in-flight turn dies with the process. Check first:
#   ~/.claude/skills/reload-fleet/tools/reload-fleet.sh --dry
set -uo pipefail

CLAUDE="${CLAUDE:-$(command -v claude 2>/dev/null || echo "$HOME/.local/bin/claude")}"
TSV="$HOME/.claude/tmux-claude-sessions.tsv"
SNAP="$HOME/.claude/bin/tmux-claude-snapshot.sh"
DSP="--dangerously-skip-permissions"

command -v tmux >/dev/null || { echo "no tmux on PATH"; exit 1; }
[ -x "$CLAUDE" ] || { echo "claude not found at '$CLAUDE' — set \$CLAUDE"; exit 1; }

refresh() { [ -x "$SNAP" ] && zsh "$SNAP" >/dev/null 2>&1; return 0; }

# has_flag <pane_tty_basename> -> yes|no|?
has_flag() {
  local want="$1" pid t
  for f in "$HOME"/.claude/sessions/*.json; do
    [ -e "$f" ] || continue
    pid=$(sed -n 's/.*"pid":\([0-9]*\).*/\1/p' "$f")
    [ -n "$pid" ] || continue
    t=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')
    if [ "$t" = "$want" ]; then
      ps -ww -o args= -p "$pid" 2>/dev/null | grep -q -- "$DSP" && echo yes || echo no
      return
    fi
  done
  echo "?"
}

list() {
  refresh
  [ -f "$TSV" ] || { echo "no snapshot at $TSV"; exit 1; }
  printf "%-24s %-6s %-6s %s\n" SESSION PANE DSP SID
  while IFS=$'\t' read -r sess win pane cwd sid flags; do
    [ -n "${sess:-}" ] || continue
    local line tty p
    line=$(tmux list-panes -t "$sess" -F '#{pane_id} #{pane_tty}' 2>/dev/null | head -1) || continue
    p=${line%% *}; tty=${line##* }
    [ -n "$p" ] || continue
    printf "%-24s %-6s %-6s %s\n" "$sess" "$p" "$(has_flag "${tty##*/}")" "$sid"
  done < "$TSV"
}

[ "${1:-}" = "--list" ] && { list; exit 0; }

SESS="${1:?usage: tmux-claude-respawn.sh <tmux-session> [--no-dsp] | --list}"
ADD="$DSP"
[ "${2:-}" = "--no-dsp" ] && ADD=""

refresh
[ -f "$TSV" ] || { echo "no snapshot at $TSV"; exit 1; }

SID=$(awk -F'\t' -v s="$SESS" '$1==s {print $5; exit}' "$TSV")
[ -n "$SID" ] || { echo "no sessionId for tmux session '$SESS' (try --list)"; exit 1; }
PANE=$(tmux list-panes -t "$SESS" -F '#{pane_id}' 2>/dev/null | head -1)
[ -n "$PANE" ] || { echo "no pane for tmux session '$SESS'"; exit 1; }

echo "respawning $SESS  pane $PANE  sid $SID${ADD:+  (+ $ADD)}"
tmux respawn-pane -k -t "$PANE" "exec \"$CLAUDE\" --resume $SID${ADD:+ $ADD}" \
  && echo "done — conversation resumes in place; pane, cwd and dashboard entry preserved"
