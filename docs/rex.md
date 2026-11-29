# Rex

[`rex/mu-crew.lua`](../rex/mu-crew.lua) mirrors your tmux `muster` and `murmur` bindings in Rex under a one-shot `cmd+b` leader mode (leaving `ctrl+b` free for tmux panes opened inside Rex), plus `cmd+j` for the floating `muster` agent picker. [muster](https://github.com/mu-crew/muster) runs natively in Rex panes: it lists Rex sessions beside tmux ones and Enter crosses between them.

## Requirements

- Rex.app with **Remote Control** enabled in settings.
- `muster` 3.0+ on `PATH`: `npm install -g @mu-crew/muster` (TPM is not needed for Rex, and its plugin directory is not on the default `path`).
- `murmur` 3.1.2+ (`npm install -g @mu-crew/murmur`) for agent state, `murmur dash --popup` (the `murmur_dash` action), and cross-mux jumping.
- `fzf` 0.46+, Python 3.11+ and `tmux` on `path` for muster itself.

The Rex server runs with launchd's `PATH`, so `setup()` hands each popup its own `PATH` (see the `path` option) instead of relying on your shell's.

## Setup

Add the clone's `rex/` to `package.path` in `~/.config/rex/init.lua` and call `setup()` (a bare `require` binds nothing):

```lua
package.path = os.getenv("HOME") .. "/.local/share/mu-crew-dotfiles/rex/?.lua;" .. package.path
require("mu-crew").setup()
```

[`rex/init.example.lua`](../rex/init.example.lua) is the same file. Verify with `rex config check`, then `rex config reload`.

### Default bindings

| Key | Action | What it does |
| --- | --- | --- |
| `cmd+j` | `muster_agents` | Floating `muster pick-and-connect --mode agents` popup (90% layer) |
| `cmd+b` then `s` | `muster_open` | Floating `muster pick-and-connect` session/project/agent popup (90% layer) |
| `cmd+b` then `a` | `muster_agents` | Floating `muster pick-and-connect --mode agents` popup |
| `cmd+b` then `G` | `murmur_dash` | Floating `murmur dash` popup (90% layer) |
| `cmd+b` then `T` | `session_name_from_cwd` | Rename the current Rex session to the focused pane's directory name |

### Options

All fields are optional:

| Option | Default | Notes |
| --- | --- | --- |
| `key` | `"cmd+j"` | Direct key for `muster_agents`. `false` or `""` binds none. |
| `leader` | `"cmd+b"` | One-shot exclusive `mu_crew_leader` mode (`s`, `a`, `G`, `T`). `false` or `""` disables it. |
| `muster_key` | `false` | Optional direct key for `muster_open`. |
| `dash_key` | `false` | Optional direct key for `murmur_dash`. |
| `rename_key` | `false` | Optional direct key for `session_name_from_cwd`. |
| `path` | `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, plus existing `mise`/`asdf`/`volta` shims | List or `:` string where `murmur`, `rex`, `muster` (and its `fzf`, `tmux`, `python3`) live: put your npm global bin here if it is none of the defaults (`$(npm prefix -g)/bin`). `/usr/bin:/bin:/usr/sbin:/sbin` always follow. |
| `murmur` | `"murmur"` | Command name on `path` or absolute path. |
| `rex` | `"rex"` | Command name on `path` or absolute path. |
| `muster` | `"muster"` | Command name on `path` or absolute path. |
