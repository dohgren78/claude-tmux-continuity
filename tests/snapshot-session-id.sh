#!/usr/bin/env bash
# Test for tmux-claude-snapshot.sh: after a /clear, the saved id is the open
# conversation, not the one listed in the record's formerNames. Runs against a
# private tmux server and a stand-in claude; nothing of the real setup is touched.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
T=$(mktemp -d)
cleanup() {
  [[ -S "$T/tmux/tmux-$(id -u)/default" ]] && tmux -S "$T/tmux/tmux-$(id -u)/default" kill-server 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
export HOME="$T/home"
unset TMUX; export TMUX_TMPDIR="$T/tmux"
mkdir -p "$HOME/.claude/sessions" "$T/tmux" "$T/fake"
cp /bin/sleep "$T/fake/claude"; codesign --force -s - "$T/fake/claude" >/dev/null 2>&1 || true
( "$T/fake/claude" 0 ) 2>/dev/null || { echo "SKIP: the copied sleep does not run here"; exit 0; }

OPEN=11111111-1111-4111-8111-111111111111
LEFT=22222222-2222-4222-8222-222222222222
tmux new-session -d -s demo "exec '$T/fake/claude' 60"
pid=$(tmux display-message -p -t demo '#{pane_pid}')
sleep 1
printf '{"pid":%s,"sessionId":"%s","status":"idle","formerNames":[{"name":"x","until":1,"sessionId":"%s"}]}' \
  "$pid" "$OPEN" "$LEFT" > "$HOME/.claude/sessions/$pid.json"
CLAUDE_SNAPSHOT_QUIET=1 zsh "$ROOT/tmux-claude-snapshot.sh" >/dev/null
got=$(cut -f5 "$HOME/.claude/tmux-claude-sessions.tsv" 2>/dev/null)
if [[ "$got" == "$OPEN" ]]; then echo "PASS the open conversation is saved"; else echo "FAIL saved '${got:-nothing}', want $OPEN"; exit 1; fi
