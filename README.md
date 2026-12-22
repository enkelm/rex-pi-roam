# rex-pi-roam

Native [Rex](https://www.superlogical.com/rex) custom Lua TUI blocks (`rex.block_type` + `rex.tui`) for [Pi Roam](https://pi.dev) — browse Workspaces, Projects, Sessions, **Things**, and Inbox requests, inspect/edit Things & Markdown documents, and chat with live streaming Pi Roam agents directly inside Rex splits.

## Block Flavors

| Flavor | Purpose |
| --- | --- |
| `com.enkelm.piroam.explorer` | Workspaces/Projects/Sessions tree, Things list (local & inherited), Inbox requests, live filter, CRUD, and native Rex split launching. |
| `com.enkelm.piroam.session` | Live streaming Pi Roam agent conversation with inline composer, steer/follow-up mode, abort, compact, and subagent switching. |
| `com.enkelm.piroam.thing` | Inspector & editor for Pi Roam Things: Markdown docs, Instructions, interactive boolean/coding-tool switches, Inbox approval requests, and generic JSON state for any custom Thing kind. |

## Architecture

- **Lua UI (`plugin.lua`, `lib/*.lua`)** runs inside Rex's built-in Lua block plugin host (`rex.block_type` + `rex.tui`).
- **Chord Bridge (`bridge/bridge.mjs`)** is spawned once per plugin via `rex.exec.start` using Pi Roam's own bundled Node runtime, `@earendil-works/chord`, and `@earendil-works/pi-roam/v1` contracts (zero extra dependencies).
- **Local Auth:** On first launch, the bridge asks Pi Roam's local `server.sock` for an owner sign-in link, exchanges it for a persistent owner token, and stores it at `~/.config/rex/pi-roam-token` (`0600`).

## Installation

Symlink into `~/.config/rex/rex-pi-roam` and add to `~/.config/rex/init.lua`:

```lua
require("rex-pi-roam").setup()
```

Then reload Rex:

```sh
rex config check && rex config reload
```

## Keybindings

### Global Rex Shortcuts (configurable via `setup{ keys = ... }`)
- `Ctrl+Cmd+R` — Open Pi Roam Explorer in a left split (`pi_roam_open`)
- `Ctrl+Shift+Cmd+R` — Open Pi Roam Explorer in a new tab (`pi_roam_open_tab`)

### Explorer (`com.enkelm.piroam.explorer`)
- `j` / `k` / `↑` / `↓` — Move selection (`g` / `G` top/bottom, mouse click/double-click supported)
- `1`–`4` / `Tab` — Switch tabs (`All`, `Places`, `Things`, `Inbox`)
- `/` — Live filter by name or kind (`Esc` clears)
- `Enter` / `l` — Drill into Project, or open Session / Thing / Request in a native Rex split
- `Backspace` / `h` / `-` — Navigate to parent workspace
- `n` — New Session here (opens chat split immediately)
- `P` — New Project here
- `t` — New Thing here (`doc`, `instructions`, or any kind name)
- `r` — Rename selected Thing or Workspace
- `H` — Toggle Hide / Disable here for selected Thing
- `d` — Delete Thing or Archive Workspace (asks for confirmation)
- `R` — Reconnect bridge
- `q` — Close pane

### Session Chat (`com.enkelm.piroam.session`)
- Starts in Compose mode: type and press `Enter` to send, `Esc` for Scroll/Normal mode
- `Ctrl+F` — Toggle `steer` vs `followUp` when busy
- `Ctrl+C` (or `x` in Normal mode) — Abort active turn
- `i` — Return to Compose mode
- `j` / `k` / `PgUp` / `PgDn` — Scroll transcript
- `c` — Compact conversation
- `Tab` — Cycle between main and subagent conversations
- `T` — Open this session's Things explorer in a split

### Thing Inspector / Editor (`com.enkelm.piroam.thing`)
- **Switches (`pi.prompt.*`, `pi.tools.coding`)**: `j`/`k` navigate, `Space`/`Enter` toggles live
- **Markdown / Instructions**: `a` append, `e` edit/replace
- **Inbox Request**: `a` approve, `x` decline, `r` custom reply
- **All Things**: `y` copy content/JSON, `H` hide/show here, `q` close
