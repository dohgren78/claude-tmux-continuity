#!/bin/zsh
# Snapshot every tmux pane's live Claude Code session so it can be resumed
# verbatim after a reboot.
# Output TSV: <tmux_session>\t<window>\t<pane>\t<cwd>\t<claude_session_id>\t<launch_flags>
# The 6th field is appended, so readers that only take the first five still work.
# Run periodically (launchd) so the map is always current before any reboot.
#
# Ground truth is the LIVE PROCESS's OWN session json — validated by mtime.
#
# Two failure modes, pulling in opposite directions:
#  - pid reuse: <pid>.json outlives its process; when the OS reuses the pid, the
#    stale file maps a live pane to a DEAD session's id (observed 2026-07-10:
#    three panes resumed onto the wrong transcripts). Argv looks safer here...
#  - sessionId drift: ...but a resumed session can MINT A NEW sessionId, so argv
#    (`--resume <old-uuid>`) goes stale while the json stays correct (observed
#    2026-07-11: TSV pointed a live pane at its pre-resume conversation fork).
#
# The rule that survives both: trust <pid>.json IFF its mtime >= the process's
# start time. A live claude rewrites its json continuously (busy/idle flips), so
# a fresh mtime proves the file belongs to THIS process; a dead predecessor's
# json can never be newer than the reused pid's start. Argv is only a fallback
# for the brief window before a brand-new session first writes its json.
# launchd runs this with a bare PATH (no Homebrew), where tmux is not found.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
OUT="$HOME/.claude/tmux-claude-sessions.tsv"
# Panes whose id came from argv in the last run, and why: <pid>\t<reason>\t<argv id>.
# An id from argv can be stale (see above), so this is where to look when a pane
# was restored to the wrong conversation. Removed when no pane needed the fallback.
FALLBACKS="$HOME/.claude/tmux-claude-snapshot.fallbacks"
rm -f "$FALLBACKS.tmp"
SESSDIR="$HOME/.claude/sessions"
TMP="$(mktemp)"

command -v tmux >/dev/null 2>&1 || exit 0
tmux info >/dev/null 2>&1 || exit 0   # no server, nothing to snapshot

UUID='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

# tty -> pid of the interactive claude on it. Excludes the daemon and the
# bg-spare / bg-pty-host helpers: those are not sessions and carry no transcript.
typeset -A CLAUDE_PID
while read -r pid tty cmd; do
  [ "$tty" = "??" ] && continue                        # no controlling terminal
  case "$cmd" in
    *bg-spare*|*bg-pty-host*|*"daemon run"*) continue ;;
  esac
  case "${cmd%% *}" in                                 # argv[0] must be claude itself
    claude|*/claude) ;;
    *) continue ;;
  esac
  [ -n "${CLAUDE_PID[$tty]}" ] || CLAUDE_PID[$tty]="$pid"   # lowest pid on the tty wins
done < <(ps -eo pid=,tty=,command= | sort -n)

# sid_of <pid> — the pid's own session json when provably live (mtime >= proc
# start), else argv. Json first because a resumed session can mint a new
# sessionId, leaving argv's `--resume <uuid>` pointing at the old conversation.
sid_of() {
  local pid="$1" argv sid f jpid jsid jm ps_start
  f="$SESSDIR/$pid.json"
  local why="no session file"
  if [ -f "$f" ]; then
    # Top-level keys only: after a /clear, "formerNames" holds the sessionId of the
    # conversation left behind, and a text match picks that one (seen 2026-12-22).
    jpid=$(/usr/bin/plutil -extract pid raw -o - "$f" 2>/dev/null) || jpid=""
    jsid=$(/usr/bin/plutil -extract sessionId raw -o - "$f" 2>/dev/null) || jsid=""
    why="session file names another pid or no session id"
    if [ "$jpid" = "$pid" ] && [ -n "$jsid" ]; then
      why="session file older than the process, or the start time is unreadable"
      jm=$(/usr/bin/stat -f %m "$f" 2>/dev/null)
      ps_start=$(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null)
      ps_start=$(LC_ALL=C /bin/date -j -f "%a %b %d %T %Y" "${ps_start## }" +%s 2>/dev/null)
      # json written during THIS process's lifetime -> it is this process's json
      if [ -n "$jm" ] && [ -n "$ps_start" ] && [ "$jm" -ge "$ps_start" ]; then
        print -r -- "$jsid"; return 0
      fi
    fi
  fi
  argv=$(ps -o command= -p "$pid" 2>/dev/null)
  sid=$(print -r -- "$argv" | grep -oE "(--resume|--session-id)[= ]+$UUID" | grep -oE "$UUID" | head -1)
  [ -n "$sid" ] || return 1
  print -r -- "$pid"$'\t'"$why"$'\t'"$sid" >>| "$FALLBACKS.tmp"
  print -r -- "$sid"
}

# Launch-time flags that CANNOT be recovered from the transcript, so they must be
# carried across a resume. `--dangerously-skip-permissions` is the case that bit us:
# a restore/reload respawned `claude --resume <sid>` with no flags, the session came
# back silently downgraded, and the mode simply vanished from the Shift-Tab cycle with
# no error to explain it. Snapshot captures them from the LIVE process; restore
# replays them. Append to this array to preserve more.
typeset -a PRESERVE_FLAGS
PRESERVE_FLAGS=(--dangerously-skip-permissions)

# flags_of <pid> — the preserved flags this process was launched with, space-joined.
# -ww so a long argv is never truncated mid-flag. Empty when none apply.
flags_of() {
  local pid="$1" argv f out=""
  argv=$(ps -ww -o command= -p "$pid" 2>/dev/null) || return 0
  for f in $PRESERVE_FLAGS; do
    case "$argv" in *"$f"*) out="${out:+$out }$f" ;; esac
  done
  print -r -- "$out"
}

MISSING=0
while IFS='|' read -r tty sess win pane cwd; do
  t="${tty##*/}"
  pid="${CLAUDE_PID[$t]}"
  [ -n "$pid" ] || continue                 # no claude in this pane
  sid=$(sid_of "$pid") || { MISSING=$((MISSING+1)); continue; }
  flags=$(flags_of "$pid")
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$sess" "$win" "$pane" "$cwd" "$sid" "$flags" >> "$TMP"
done < <(tmux list-panes -a -F '#{pane_tty}|#{session_name}|#{window_index}|#{pane_index}|#{pane_current_path}')

if [ -f "$FALLBACKS.tmp" ]; then mv -f "$FALLBACKS.tmp" "$FALLBACKS"; else rm -f "$FALLBACKS"; fi
if [ -s "$TMP" ]; then
  sort -u "$TMP" -o "$TMP"
  mv "$TMP" "$OUT"
  COUNT=$(grep -c . "$OUT")
  echo "snapshot: $COUNT sessions -> $OUT"
  [ "$MISSING" -gt 0 ] && echo "snapshot: $MISSING pane(s) ran claude with no resolvable session id" >&2
  # CLAUDE_SNAPSHOT_QUIET=1 (set by the launchd timer): no status-line message
  # every five minutes.
  [ -n "$CLAUDE_SNAPSHOT_QUIET" ] || tmux display-message -d 3000 "Claude snapshot: $COUNT sessions saved" 2>/dev/null || true
  if [ -n "$CLAUDE_SNAPSHOT_NOTIFY" ]; then
    terminal-notifier -title "Claude Snapshot" -message "$COUNT sessions saved" -sound default 2>/dev/null || true
  fi
else
  rm -f "$TMP"
  echo "snapshot: no live claude sessions found; kept existing $OUT" >&2
fi
