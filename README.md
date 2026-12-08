# mu-crew dotfiles

Shared wiring for [mu](https://github.com/mu-crew/mu), [murmur](https://github.com/mu-crew/murmur), [mule](https://github.com/mu-crew/mule), [muzzle](https://github.com/mu-crew/muzzle) and [muster](https://github.com/mu-crew/muster): agent state in tmux tabs and pane borders, status pill and system probes, the session and agent pickers in tmux and Rex, OSC 7501/7577 harness bridges, notifications, and ssh config.

It adds wiring, not a theme. Your status line, colours and other keys stay yours.

## Requirements

- **vtmux >= 3.8-rc3** (with `set -s vtmux-program-status on` and `set -s vtmux-program-resume on`) or **Rex**, for live OSC 7501/7577 state and native focus clearing.
  - Vanilla tmux 3.8 works with reduced functionality (no live glyphs; `crashed` dead panes still work). Stay on murmur 2.x (`release/2.x`) for vanilla tmux.
- **murmur 3.0+** for keys, the status pill, and multi-machine counts (without it, keys report it missing and the pill stays empty). **murmur 3.1.2+** for the `G` dash popup and Rex `murmur_dash`, which run `murmur dash --popup`.
- **[muster](https://github.com/mu-crew/muster) 3.1+** for the session and agent pickers (`prefix s` / `a` / `g` / `T` in tmux, `cmd+j` and `cmd+b s` / `a` in Rex). It needs tmux 3.2+, fzf 0.46+ and Python 3.11+ itself.
- **Nerd Font** for default glyphs (or set `@mu_crew_ascii 1`), **fzf** for the workstream picker (`u`), **Python 3.11+** for the poller and Grok/Muse bridges.

## Install

1. Install the tools. The tmux keys and Rex bindings call `murmur` and `muster`, so put both on `PATH` (and `murmur init` once per node):

   ```sh
   npm install -g @mu-crew/murmur @mu-crew/muster
   murmur init
   ```

2. Clone this repo:

   ```sh
   git clone https://github.com/mu-crew/dotfiles ~/.local/share/mu-crew-dotfiles
   ```

3. Wire your multiplexer.

**tmux** (`~/.tmux.conf`). With vtmux, turn on program status and resume. `mu-crew.conf` forwards the session keys to muster and runs `muster bind`, which binds `s` / `a` / `g` / `T`, so there is no muster plugin to install:

```tmux
set -s vtmux-program-status on
set -s vtmux-program-resume on

source-file ~/.local/share/mu-crew-dotfiles/tmux/mu-crew.conf

set -ag status-right '#{E:@mu_crew_pill}'
set -g window-status-format ' #I #W#{E:@mu_crew_window_glyph} '
set -g window-status-current-format ' #I #W#{E:@mu_crew_window_glyph} '
```

The npm install above puts `muster` on `PATH` for Rex, scripts and `muster bind`, so `npm update -g @mu-crew/muster` is the only update step. Do not also load muster's TPM plugin. To bind the keys yourself (with TPM or `run-shell "muster bind"`), set `@mu_crew_session_keys off`.

**Rex** (`~/.config/rex/init.lua`; no TPM involved, only the npm-installed `murmur`, `muster` and `rex` on `PATH`, see [`docs/rex.md`](docs/rex.md)):

```lua
package.path = os.getenv("HOME") .. "/.local/share/mu-crew-dotfiles/rex/?.lua;" .. package.path
require("mu-crew").setup()
```

To pin a version, check out a commit (this repo has no release tags):

```sh
git -C ~/.local/share/mu-crew-dotfiles checkout <commit>
```

and bump it when you update `murmur` or `muster`; the tmux and Rex files track their CLIs.

## What's in this repo

| Component | Entry point | Docs |
| --- | --- | --- |
| tmux status, glyphs, keys, probes | [`tmux/mu-crew.conf`](tmux/mu-crew.conf) | [`docs/tmux.md`](docs/tmux.md) |
| Rex `cmd+j` agent picker and `cmd+b` leader (muster, murmur dash) | [`rex/mu-crew.lua`](rex/mu-crew.lua) | [`docs/rex.md`](docs/rex.md) |
| Grok OSC 7577 resume bridge | [`grok/osc7577`](grok/osc7577) | [`docs/harnesses.md`](docs/harnesses.md#grok-osc-7577-bridge) |
| Pi OSC 7577 resume extension | [`pi/osc7577.ts`](pi/osc7577.ts) | [`docs/harnesses.md`](docs/harnesses.md#pi-osc-7577-extension) |
| Harness hook examples (`mu`, `muzzle`, murmur 2.x) | `claude/`, `codex/`, `grok/`, `muse/` | [`docs/harnesses.md`](docs/harnesses.md#harness-hooks-mu-and-muzzle) |
| Desktop notifications | [`murmur/on-attention`](murmur/on-attention) | [Notifications](#notifications) |
| Post-upgrade init runner | [`scripts/crew-init`](scripts/crew-init) | Runs `murmur`/`mu`/`muzzle`/`museum`/`mule` inits + syncs `pi` extensions (Nix `share/pi` or npm) |
| SSH ControlMaster / mule snippet | [`ssh/mu-crew.conf`](ssh/mu-crew.conf) | [ssh](#ssh) |
| Test suites | `tests/test.sh` + unit tests | [`docs/tests.md`](docs/tests.md) |

## Notifications

[`murmur/on-attention`](murmur/on-attention) sends one desktop notification per new `done`, `blocked`, `error` or `crashed` event (skipping `done` from orchestrated crew agents):

```sh
ln -s ~/.local/share/mu-crew-dotfiles/murmur/on-attention ~/.config/murmur/on-attention
```

- **Linux:** `notify-send -a murmur` (`done` normal; `blocked`/`error`/`crashed` critical). For mako, set `max-icon-size=72` under `[app-name=murmur]` if 64px feels small.
- **macOS:** `terminal-notifier` (with icon), else `osascript`.
- **Icons:** 128px rounded frame in `MURMUR_HOST_COLOR` with `MURMUR_GLYPH` in `MURMUR_KIND_COLOR`, rendered once with ImageMagick (`magick`) and cached in `~/.cache/murmur/`. Override fill/font with `MURMUR_ICON_BASE` (default `#1e1e2e`) and `MURMUR_ICON_FONT` (default `JetBrainsMono Nerd Font`). Falls back to no icon if `magick` or the font is missing.
- **Test:** `MURMUR_KIND=blocked MURMUR_AGENT=test MURMUR_HOST=$(hostname) MURMUR_HOST_COLOR='#cba6f7' MURMUR_GLYPH=$'\uf075' MURMUR_KIND_COLOR='#fab387' murmur/on-attention`.

## ssh

[`ssh/mu-crew.conf`](ssh/mu-crew.conf) is an `Include` snippet for `~/.ssh/config`: shared ControlMaster for 2FA hosts, `MaxSessions 1` guidance, and a dedicated socket for `mule`. Background: murmur's [SSH.md](https://github.com/mu-crew/murmur/blob/main/SSH.md).

## Related

- [mu-crew](https://github.com/mu-crew): the org, with the stance and design rules these files follow.
- [muster](https://github.com/mu-crew/muster): the session and agent picker (tmux and Rex), reading `#{session_program_state}` and murmur's agent list. Formerly `tsesh`.

---

Part of [mu-crew](https://github.com/mu-crew). Written mostly by AI coding agents, with a human reviewing what ships, and built for running them.
