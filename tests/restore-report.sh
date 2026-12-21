#!/usr/bin/env bash
# Test for tmux-claude-restore.sh: every row gets its resume, and the report
# names a pane stopped at a prompt, one that did not start, and one whose saved
# conversation is older than another of its project. Runs against a private
# tmux server and a stand-in claude; nothing of the real setup is touched.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
T=$(mktemp -d)
cleanup() {
  # Only ever the private server under $T, never the user's own.
  [[ -S "$T/tmux/tmux-$(id -u)/default" ]] && tmux -S "$T/tmux/tmux-$(id -u)/default" kill-server 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
fail=0
ok()  { echo "PASS $1"; }
bad() { echo "FAIL $1"; fail=1; }

export HOME="$T/home"
unset TMUX; export TMUX_TMPDIR="$T/tmux"
mkdir -p "$HOME/.claude/bin" "$HOME/.claude/projects" "$T/tmux" "$T/fake"
: > "$HOME/.zshrc"   # no first-run wizard in the panes

# Stand-in claude: tmux reports the executable's name, so it must be called
# claude. macOS kills a copied system binary until it is signed again.
cp /bin/sleep "$T/fake/claude"; codesign --force -s - "$T/fake/claude" >/dev/null 2>&1 || true
( "$T/fake/claude" 0 ) 2>/dev/null || { echo "SKIP: the copied sleep does not run here"; exit 0; }
cat > "$T/launcher" <<L
#!/bin/sh
case "\$PWD" in */trust) printf 'Trust this folder?\n' ;; */fail) exit 1 ;; esac
exec "$T/fake/claude" 300
L
chmod +x "$T/launcher"
printf '#!/bin/sh\nprintf "%%s|%%s" "$1" "$2" > "%s/notified"\n' "$T" > "$HOME/.claude/bin/tmux-claude-notify"
chmod +x "$HOME/.claude/bin/tmux-claude-notify"

# conv <cwd> <sid> <iso> [entrypoint]
conv() {
  local d="$HOME/.claude/projects/$(printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g')"
  mkdir -p "$d" "$1"
  printf '{"type":"assistant","entrypoint":"%s","timestamp":"%s.000Z"}\n' "${4:-cli}" "$3" >> "$d/$2.jsonl"
}
A=aaaaaaaa-0000-4000-8000-00000000000
conv "$T/ok"    "${A}1" 2026-01-01T10:00:00
conv "$T/ok"    "${A}9" 2026-01-02T10:00:00 sdk-cli     # headless run: not a newer conversation
conv "$T/trust" "${A}2" 2026-01-01T10:00:00
conv "$T/old"   "${A}3" 2026-01-01T10:00:00
conv "$T/old"   "${A}8" 2026-01-02T10:00:00             # unclaimed and newer
conv "$T/fail"  "${A}4" 2026-01-01T10:00:00
{
  printf 's_ok\t0\t0\t%s\t%s\t\n'    "$T/ok"    "${A}1"
  printf 's_trust\t0\t0\t%s\t%s\t\n' "$T/trust" "${A}2"
  printf 's_old\t0\t0\t%s\t%s\t--some-flag\n' "$T/old" "${A}3"
  printf 's_fail\t0\t0\t%s\t%s\t\n'  "$T/fail"  "${A}4"
} > "$HOME/.claude/tmux-claude-sessions.tsv"

CLAUDE="$T/launcher" CLAUDE_RESTORE_REPORT_DELAY=3 zsh "$ROOT/tmux-claude-restore.sh" >/dev/null 2>&1
for _ in $(seq 1 40); do [[ -s "$T/notified" ]] && break; sleep 0.5; done
LOG="$HOME/.claude/tmux-claude-restore.log"
msg=$(cat "$T/notified" 2>/dev/null)

grep -q "restore s_old -> --resume ${A}3 --some-flag" "$LOG" && ok "resume sent with its flags" || bad "resume sent with its flags"
[[ "$msg" == "Claude sessions restored|4 restored."* ]] && ok "one notification with the count" || bad "one notification with the count ($msg)"
[[ "$msg" == *"Waiting on a prompt: s_trust (trust prompt)."* ]] && ok "pane at the trust prompt reported" || bad "pane at the trust prompt reported"
[[ "$msg" == *"Did not start: s_fail."* ]] && ok "failed resume reported" || bad "failed resume reported"
[[ "$msg" == *"Maybe on an older conversation: s_old."* ]] && ok "older conversation reported" || bad "older conversation reported"
[[ "$msg" != *"s_ok"* ]] && ok "healthy pane not mentioned" || bad "healthy pane not mentioned"
grep -q "report: s_old resumed ${A}3, but ${A}8 was active later" "$LOG" && ok "log names the newer conversation" || bad "log names the newer conversation"

# A second run leaves running panes alone and sends no second report.
rm -f "$T/notified"
out=$(CLAUDE="$T/launcher" CLAUDE_RESTORE_REPORT_DELAY=1 zsh "$ROOT/tmux-claude-restore.sh" 2>&1)
[[ "$out" == *"skip s_ok (claude running)"* ]] && ok "second run skips running panes" || bad "second run skips running panes"

exit $fail
