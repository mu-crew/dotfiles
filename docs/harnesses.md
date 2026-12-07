# Harnesses

Under vtmux >= 3.8-rc3 or Rex, harnesses report live state over OSC 7501 (program status) and relaunch commands over OSC 7577 (program resume):

| Harness | OSC 7501 (status) | OSC 7577 (resume) | Notes |
| --- | --- | --- | --- |
| Claude Code (>= 2.1.295) | native | — | — |
| Codex (>= 0.164.0) | native | — | — |
| Pi (>= 1.1.0) | native | [`pi/osc7577.ts`](../pi/osc7577.ts) | Extension needed until Pi emits 7577 natively |
| Grok (`grok`) | native | [`grok/osc7577`](../grok/osc7577) | Set `program_status = "on"` in `~/.grok/config.toml` for remote/plain tmux |
| Muse Code | [`muse/osc7501`](../muse/osc7501) | — | Hook settings are in `muse/settings.json` |

## Grok OSC 7577 bridge

Grok emits OSC 7501 natively (`[ui.notifications] program_status = "on"` in `~/.grok/config.toml` — required inside remote/plain tmux where `auto` does not probe), but does not yet emit OSC 7577 natively. [`grok/osc7577`](../grok/osc7577) reads Grok's hook JSON from stdin and — when `$OSC7577_TOKEN` is set (`vtmux-program-resume on`) — signs an OSC 7577 record (`argv=["grok","--resume",<session id>]` plus cwd) for the nearest non-shell ancestor process on `SessionStart`/`UserPromptSubmit`, clearing it on `SessionEnd` (ignoring subagent teardowns). It writes to `/dev/tty` (or the nearest ancestor's tty), always exits 0, and prints nothing.

Add it to `~/.grok/hooks/hooks.json` for `SessionStart`, `UserPromptSubmit`, and `SessionEnd`:

```json
{ "type": "command", "command": "$HOME/.local/share/mu-crew-dotfiles/grok/osc7577" }
```

Remove it once Grok ships native OSC 7577.

## Muse Code bridge

Merge the bridge entries from the Muse example into `~/.config/muse/settings.json`. The bridge writes status to `/dev/tty` or to the nearest ancestor's tty when Muse detaches a hook. Muse clears the hook environment, which leaves the bridge without the token required to sign an OSC 7577 resume record.

Keep `Interrupt` asynchronous. The bridge tracks the owning session and its active `turn_id` per tty. A top-level `SessionStart` takes ownership, including when `/new` starts a session in the same process. The bridge ignores nested `muse exec` hooks and accepts interrupts only for the active turn. Once a turn reports `done` or `error`, any later interrupt for that turn is dropped.

## Pi OSC 7577 extension

Pi emits OSC 7501 natively, but not OSC 7577. Without a live `#{pane_resume_command}`, a finished Pi pane loses its idle glyph in tmux and disappears from `murmur` and `muster` as soon as vtmux clears `done`/`error` on focus.

[`pi/osc7577.ts`](../pi/osc7577.ts) signs and writes `argv=["pi","--session",<file>]` plus session cwd to `/dev/tty` on `session_start` and clears it on `session_shutdown` (not on `/reload`). No-op without `$OSC7577_TOKEN` or for ephemeral sessions.

Enable it in `~/.pi/agent/settings.json`:

```json
{
  "extensions": ["~/.local/share/mu-crew-dotfiles/pi/osc7577.ts"]
}
```

Or symlink it into `~/.pi/agent/extensions/osc7577.ts`. Remove it once Pi ships native OSC 7577.

## Harness hooks (`mu` and `muzzle`)

For keep-driving (`mu`) and command queueing (`muzzle`), each tool's `init` merges its own hook entries into the harness config files without touching other entries:

```sh
mu init       # Stop hooks, turn recorders, and mu skills
muzzle init   # shell-command queueing hook
```

- `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, and `GROK_HOME` relocate Claude Code's, Codex's, and Grok's files when set and non-empty.
- Codex asks you to trust new or changed hooks once (`/hooks`).
- Grok gates even global hooks behind folder trust until trusted (`--trust`, `/hooks-trust`, or `GROK_FOLDER_TRUST=0`). Grok also scans `~/.claude/settings.json` by default (`[compat.claude] hooks = true`).
- Muse's `Stop` hook runs `mu hook record muse || true`. It records the session ID, completed turn count, and last assistant text. The bridge reports the pane status separately.
- `mu init` installs skills into `~/.claude/skills`, `~/.codex/skills`, and `~/.grok/skills` (never `~/.agents/skills`).

### Checked-in hook examples

The Claude Code, Codex, Grok, and Muse Code examples include the `mu` and `muzzle` hooks. Grok and Muse also include their OSC bridges. When upgrading to murmur 3.x, remove old `murmur hook` entries from these configs.

| Harness | Example | Target path |
| --- | --- | --- |
| Claude Code | [`claude/settings.json`](../claude/settings.json) | `~/.claude/settings.json` |
| Codex | [`codex/hooks.json`](../codex/hooks.json) | `~/.codex/hooks.json` |
| Grok | [`grok/hooks.json`](../grok/hooks.json) | `~/.grok/hooks/hooks.json` |
| Muse Code | [`muse/settings.json`](../muse/settings.json) | `~/.config/muse/settings.json` (`hooks` key) |
| OpenCode | [`opencode/plugins/murmur/tui.ts`](../opencode/plugins/murmur/tui.ts) | `~/.config/opencode/plugins/murmur/tui.ts` (attention-only `murmur notify` plugin for OpenCode 2 + murmur 2.x) |

[`codex/config.toml`](../codex/config.toml) explains why `~/.codex/config.toml` needs no inline hook or `notify` entries.
