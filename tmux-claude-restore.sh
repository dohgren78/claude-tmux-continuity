#!/bin/zsh
# Restore every Claude Code session into its tmux session after a reboot.
# Reads the snapshot TSV and fires `claude --resume <id>` in each named tmux
# session. Idempotent: a pane already running claude is left alone.
# Intended to run from resurrect's @resurrect-hook-post-restore-all, or by hand.
#
# A restore can go wrong without any sign of it: a pane stops at "Trust this
# folder?" and never starts its session, a resume fails and the pane is gone, or
# the snapshot was old and a pane comes back on an earlier conversation. So a
# little later, in the background (the tmux hook returns at once), this checks
# what came back and sends ONE notification with the count and anything that
# needs a look. It only reports. Which conversation a pane should run is not
# guessed here: a newer transcript in the same project may just as well belong
# to a session you closed.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
TSV="$HOME/.claude/tmux-claude-sessions.tsv"
PROJECTS="$HOME/.claude/projects"
# Conversations parked on purpose in claude-tmux-dashboard (x): never "the newer one".
SLEPT="$HOME/.claude/.claude-dash-slept"
# Optional hook for the report: called as <title> <message> <log path>.
# Without it, terminal-notifier is used when installed.
NOTIFY_HOOK="$HOME/.claude/bin/tmux-claude-notify"
# Seconds to wait before checking the panes: claude needs time to reach either
# its prompt or a dialog.
REPORT_DELAY="${CLAUDE_RESTORE_REPORT_DELAY:-25}"
# Resolve the claude binary: $CLAUDE override -> PATH -> native-installer default.
CLAUDE="${CLAUDE:-$(command -v claude 2>/dev/null || echo "$HOME/.local/bin/claude")}"
LOG="$HOME/.claude/tmux-claude-restore.log"
[ -f "$TSV" ] || { echo "no snapshot at $TSV"; exit 1; }
[ -x "$CLAUDE" ] || { echo "claude not found at '$CLAUDE' — set \$CLAUDE or install Claude Code"; exit 1; }
tmux start-server 2>/dev/null

log() { print -r -- "$1" | tee -a "$LOG"; }

# One entry per pane this run sent a resume to: sess<TAB>target<TAB>cwd<TAB>sid
typeset -a RESTORED
while IFS=$'\t' read -r sess win pane cwd sid flags; do
  [ -z "$sess" ] && continue
  tmux has-session -t "$sess" 2>/dev/null || tmux new-session -d -s "$sess" -c "$cwd"

  # Prefer the exact saved window.pane; fall back to the session's active pane.
  target="$sess:${win:-1}.${pane:-1}"
  tmux display-message -p -t "$target" '' 2>/dev/null || target="$sess"

  cur=$(tmux display-message -p -t "$target" '#{pane_current_command}' 2>/dev/null)
  case "$cur" in
    claude|*[0-9].[0-9]*) log "skip $sess (claude running)"; continue ;;
  esac

  # ${flags} is column 6 of the snapshot: launch-time options that cannot be
  # recovered from the transcript (e.g. --dangerously-skip-permissions). Without
  # replaying them the session resumes silently downgraded, with the mode simply
  # missing and nothing to explain why. Empty for rows written by an older snapshot.
  tmux send-keys -t "$target" "cd ${cwd} && exec ${CLAUDE} --resume ${sid}${flags:+ ${flags}}" Enter
  log "restore $sess -> --resume $sid${flags:+ ${flags}}"
  RESTORED+=("$sess"$'\t'"$target"$'\t'"$cwd"$'\t'"$sid")
done < "$TSV"

log "tmux-claude-restore done. Attach: tmux attach"

# ── report ────────────────────────────────────────────────────────────────────

# last_msg <transcript>: time of its last message (YYYY-MM-DDTHH:MM:SS, UTC).
# Resuming appends lines without a timestamp, so this is not the file's mtime.
last_msg() { grep -o '"timestamp":"[^"]*"' "$1" 2>/dev/null | cut -c14-32 | sort | tail -1; }

# newer_than <cwd> <sid>: prints "<sid> <time>" when another interactive
# conversation of that project was active later than the saved one. Claimed by
# another pane, parked in the dashboard, or written by a headless run (claude -p):
# not counted. Looks at the 15 most recently written transcripts.
newer_than() {
  local dir="$PROJECTS/${1//[^A-Za-z0-9]/-}" mine f osid t best="" best_sid=""
  [ -f "$dir/$2.jsonl" ] || return 0
  mine=$(last_msg "$dir/$2.jsonl")
  [ -n "$mine" ] || return 0
  for f in "$dir"/*.jsonl(Nom[1,15]); do
    osid="${f:t:r}"
    [[ "$TAKEN" == *"|$osid|"* ]] && continue
    grep -q -m1 '"entrypoint":"cli"' "$f" 2>/dev/null || continue
    t=$(last_msg "$f")
    if [[ -n "$t" && "$t" > "$mine" && "$t" > "$best" ]]; then best="$t"; best_sid="$osid"; fi
  done
  [ -n "$best_sid" ] && print -r -- "$best_sid $best"
  return 0
}

# prompt_on <tmux target>: the dialog a claude pane is stopped at, or nothing.
prompt_on() {
  case "$(tmux capture-pane -p -t "$1" 2>/dev/null)" in
    *"Trust this folder"*|*"trust the files in this folder"*) print "trust prompt" ;;
    *"Select login method"*)                                  print "login" ;;
    *"Bypass Permissions mode"*)                              print "confirm mode" ;;
  esac
}

notify() {
  if [ -x "$NOTIFY_HOOK" ]; then
    "$NOTIFY_HOOK" "$1" "$2" "$LOG"
  elif command -v terminal-notifier >/dev/null 2>&1; then
    terminal-notifier -title "$1" -message "$2" -sound default
  fi
}

report() {
  local row sess target cwd sid cur p n
  local -a blocked failed older
  TAKEN="|$(cut -f5 "$TSV" 2>/dev/null | tr '\n' '|')"
  [ -f "$SLEPT" ] && TAKEN="${TAKEN}$(cut -f1 "$SLEPT" | tr '\n' '|')"
  for row in "${RESTORED[@]}"; do
    IFS=$'\t' read -r sess target cwd sid <<< "$row"
    cur=$(tmux display-message -p -t "$target" '#{pane_current_command}' 2>/dev/null)
    case "$cur" in
      claude|*[0-9].[0-9]*) ;;
      *) failed+=("$sess"); print -r -- "report: $sess did not start (pane runs '${cur:-nothing}')"; continue ;;
    esac
    p=$(prompt_on "$target")
    if [ -n "$p" ]; then blocked+=("$sess ($p)"); print -r -- "report: $sess waits on: $p"; fi
    n=$(newer_than "$cwd" "$sid")
    if [ -n "$n" ]; then older+=("$sess"); print -r -- "report: $sess resumed $sid, but ${n% *} was active later (${n#* } UTC)"; fi
  done
  local msg="${#RESTORED} restored."
  (( ${#blocked} )) && msg="$msg Waiting on a prompt: ${(j:, :)blocked}."
  (( ${#failed} ))  && msg="$msg Did not start: ${(j:, :)failed}."
  (( ${#older} ))   && msg="$msg Maybe on an older conversation: ${(j:, :)older}."
  print -r -- "report: $msg"
  notify "Claude sessions restored" "$msg"
}

if (( ${#RESTORED} )); then
  ( sleep "$REPORT_DELAY"; report ) >>| "$LOG" 2>&1 &!
fi
