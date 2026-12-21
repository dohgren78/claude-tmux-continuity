#!/usr/bin/env bash
# Install the Claude Code tmux session-continuity scripts: symlink them into
# ~/.claude/bin so this repo stays the source of truth (edit here -> live).
#
#   ./install.sh                    link the scripts
#   ./install.sh --timer [label]    also install a launchd agent (macOS) that runs
#                                   the snapshot every 5 minutes
#
# Why a timer: continuum saves from the tmux status line, which is only drawn
# while a client is attached. With the terminal closed, or when you work in the
# sessions from another device, nothing is saved, and a crash then restores the
# sessions as they were at the last save, hours back. The timer keeps the
# pane-to-conversation map current no matter what is attached.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HOME/.claude/bin"

# tmux is required; the automatic reboot flow also needs the TPM plugins.
command -v tmux >/dev/null 2>&1 || { echo "missing dependency: tmux (install it first)" >&2; exit 1; }
for p in tmux-resurrect tmux-continuum; do
  [ -d "$HOME/.tmux/plugins/$p" ] || echo "note: $p not found under ~/.tmux/plugins — the automatic post-reboot restore won't fire until you add it via TPM (see step 1 below)." >&2
done

mkdir -p "$BIN"

for s in tmux-claude-snapshot.sh tmux-claude-restore.sh tmux-claude-respawn.sh; do
  ln -sfn "$REPO/$s" "$BIN/$s"
  echo "linked $BIN/$s -> $REPO/$s"
done

if [ "${1:-}" = "--timer" ]; then
  [ "$(uname)" = "Darwin" ] || { echo "--timer installs a launchd agent and is macOS-only; use a cron or systemd timer for $BIN/tmux-claude-snapshot.sh" >&2; exit 1; }
  LABEL="${2:-com.claude-tmux-continuity.snapshot}"
  PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
  mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/bin/zsh</string><string>$BIN/tmux-claude-snapshot.sh</string></array>
  <key>EnvironmentVariables</key>
  <dict><key>CLAUDE_SNAPSHOT_QUIET</key><string>1</string></dict>
  <key>StartInterval</key><integer>300</integer>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/tmux-claude-snapshot.log</string>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "timer installed: $PLIST (snapshot every 5 minutes)"
fi

echo
echo "Next steps:"
echo "  1. Install tmux-resurrect + tmux-continuum via TPM."
echo "  2. Append tmux.conf.snippet to ~/.tmux.conf, then reload (prefix + I to install plugins)."
echo "  3. Optional: copy RESTORE-CLAUDE-FLEET.command to ~/Desktop as a manual restore button."
echo "  4. Optional: 'brew install terminal-notifier' for the prefix+C snapshot notification."
