# claude-tmux-continuity

Restore every Claude Code session **verbatim** after a Mac reboot — each tmux pane
comes back running `claude --resume <its own sessionId>`, not a bare shell.

Companion to [claude-tmux-dashboard](https://github.com/dohgren78/claude-tmux-dashboard)
(the live fzf overview of sessions). This repo is the reboot-survival half.

![the companion claude-tmux-dashboard overview](https://raw.githubusercontent.com/dohgren78/claude-tmux-dashboard/main/demo.gif)

## The problem

Running ~14 Claude Code sessions, one per tmux session, a reboot kills them all.
`tmux-resurrect` + `tmux-continuum` bring the *layout* back, but each pane returns as
a fresh shell — you've lost which conversation belonged where, and have to hunt through
cryptic `claude --resume` summaries to reattach each one.

## How it works

Claude Code writes `~/.claude/sessions/<pid>.json` for every **live** session
(`{pid, sessionId, cwd, ...}`). The scripts join tmux panes to those sessions on the
**controlling tty** — the one reliable key:

```
tmux pane (#{pane_tty})  <->  claude process tty (ps -o tty=)  <->  sessions/<pid>.json
```

- **`tmux-claude-snapshot.sh`** — tty-joins every pane to its `sessionId`, writes a TSV
  map to `~/.claude/tmux-claude-sessions.tsv`. Runs on every continuum save (15 min) and
  on `prefix + C`. With `CLAUDE_SNAPSHOT_NOTIFY=1` (set only by the manual `prefix + C`
  bind) it fires a macOS notification via `terminal-notifier`; the auto-saves stay silent.
- **`tmux-claude-restore.sh`** — reads the TSV and sends `cd <cwd> && exec claude --resume
  <id>` into each pane. Idempotent (skips panes already running claude). About 25 seconds
  later it checks what came back and sends one notification, for example
  `12 restored. Waiting on a prompt: webshop (trust prompt). Maybe on an older conversation: blog.`
  It reports three things a restore otherwise hides: a pane stopped at a dialog such as
  "Trust this folder?" (its session never starts until you answer), a resume that failed,
  and a pane whose saved conversation is older than another interactive conversation of
  the same project. It does not switch conversations by itself, because a newer transcript
  may also belong to a session you closed; the companion dashboard marks such a pane
  `older chat` and switches it with one key. The details go to
  `~/.claude/tmux-claude-restore.log`. The notification uses an executable
  `~/.claude/bin/tmux-claude-notify <title> <message> <log path>` if you provide one,
  else `terminal-notifier`.

tmux hooks wire them to resurrect: `@resurrect-hook-post-save-all` -> snapshot,
`@resurrect-hook-post-restore-all` -> restore. See `tmux.conf.snippet`.

**Post-reboot flow (hands-off):** boot -> tmux server auto-starts (`@continuum-boot`) ->
continuum restores the layout -> post-restore hook fires -> each pane relaunches
`claude --resume <its id>`. If auto-restore doesn't fire, double-click
`RESTORE-CLAUDE-FLEET.command`.

**Caveat, and the timer that fixes it:** continuum saves from the tmux status line, which
is only drawn while a client is attached. With the terminal closed, or while you work in
the sessions from another device, nothing is saved, and a crash restores the sessions as
they were at the last save, possibly hours back and on conversations you have since left.
`./install.sh --timer` installs a launchd agent that runs the snapshot every 5 minutes
whatever is attached. Without it the map only refreshes on continuum's 15-min save or
`prefix + C`.

**When a pane came back wrong:** if the snapshot could not read a pane's live session id
and fell back to the `--resume` id on its command line, which can be stale, it says so in
`~/.claude/tmux-claude-snapshot.fallbacks` (pid, reason, id). The file is removed when no
pane needs the fallback.

**Limitation — daemon-hosted (background / agent) sessions:** Claude Code 2.1+ can split a
session into a daemon-hosted background *job* and a thin interactive *client* that owns the
tmux pane. The tty-join captures whichever session owns the pane. For ordinary foreground
`claude` sessions (the usual case) that *is* the real conversation, so it resumes correctly.
But when a pane is a client of a background/agent job, the captured `sessionId` is the
client's — which can differ from the job's actual conversation — so `--resume` may reopen the
client rather than the work. Plain interactive sessions are unaffected. (The companion
[dashboard](https://github.com/dohgren78/claude-tmux-dashboard) resolves this by keying on the
job id; continuity may follow — see issues.)

## Install

```sh
git clone https://github.com/dohgren78/claude-tmux-continuity ~/Code/claude-tmux-continuity
cd ~/Code/claude-tmux-continuity && ./install.sh
```

`install.sh` symlinks the scripts into `~/.claude/bin` (this repo stays the source of
truth — edit here, live everywhere). `./install.sh --timer [label]` also installs the
launchd agent described above. Then append `tmux.conf.snippet` to `~/.tmux.conf`,
install the plugins (`prefix + I`), and optionally
`brew install terminal-notifier` for the snapshot notification.

## Files

| File | Purpose |
|------|---------|
| `tmux-claude-snapshot.sh` | Map live panes -> Claude sessionIds (TSV) |
| `tmux-claude-restore.sh` | Relaunch `claude --resume <id>` per pane after restore |
| `tmux.conf.snippet` | resurrect/continuum config + hooks + `prefix + C` bind |
| `RESTORE-CLAUDE-FLEET.command` | Desktop double-click fallback restore |
| `tmux-claude-respawn.sh` | Respawn one session in place, adding `--dangerously-skip-permissions` |
| `install.sh` | Symlink scripts into `~/.claude/bin`; `--timer` adds the 5-minute snapshot agent |
| `tests/restore-report.sh` | Test for the restore and its report (private tmux server) |

macOS-only (tty joins via `ps`, `terminal-notifier`). Requires Claude Code, tmux,
tmux-resurrect, tmux-continuum.

## License

[MIT](./LICENSE) — no warranty, use at your own risk.
