# rex-pi-roam

A **1:1 terminal-themed Pi Roam client living natively inside [Rex](https://www.superlogical.com/rex)** using Rex's custom Lua blocks (`rex.block_type` + `rex.tui`) paired with real native Rex terminals (`com.superlogical.terminal.shell`) and file browsers (`com.superlogical.fs.browser`), backed directly by your local Pi Roam server over Chord WebSocket RPC.

- **Always inherits your Rex terminal theme** (strictly semantic ANSI styles — zero hardcoded RGB colors, adapts seamlessly to light & dark Rex themes).
- **Native Rex primitives where they shine**:
  - Pi Roam session terminals open as **real Rex terminals** (`com.superlogical.terminal.shell`) attached live to Pi Roam's PTY via `/x/pi.terminals/attach/:session/:terminal` (`bridge/term-attach.mjs`), giving you full libghostty rendering, copy mode, mouse, fonts, and theme!
  - Pi Roam Files opens Rex's **native `com.superlogical.fs.browser`** with Quick Look & drag-and-drop.

## Block Flavors

| Flavor | Role |
| --- | --- |
| `com.enkelm.piroam.rail` | 1:1 Left Rail: `π ● default`, `+ New`, `⌕ Search`, `Pinned`, recursive Projects/Sessions tree with relative timestamps & status marks, 3-state `Things` layers (`off` → `doc` → `all`), `Archive ›`, and bottom footer (`Home`, `Inbox`, `Things`, `Settings`). |
| `com.enkelm.piroam.main` | 1:1 Main Workspace synced with the Rail: **Chat** (centered transcript, `Start of conversation`, activity/tool detail levels 1–4, live streaming, subagents, composer box, warning banner, Model & Thinking picker, Machine/Folder picker, live context meter `X/Y`, `CH %`, `$Cost`, `+` pane menu), **Start Screen**, **Home**, **Settings**, **Inbox**, **Search**, and **Thing Editor**. |
| `com.enkelm.piroam.changes` | Git Changes & Review Comments (`Vcs` contract): branch, changed files, unified diff viewer, add draft comments & send review to Pi. |
| `com.enkelm.piroam.info` | Session Info / Debug inspector (`Overview`, `Trace`, `Usage`, `Data`). |
| `com.enkelm.piroam.thing` | Standalone Thing Inspector / Editor. |

## Shortcuts

### Global Rex Shortcuts
- `Ctrl+Cmd+R` — Open full 1:1 Pi Roam workspace tab (Left Rail + Main Workspace)
- `Ctrl+Shift+Cmd+R` — Open Pi Roam Left Rail split beside current pane

### Left Rail (`com.enkelm.piroam.rail`)
- `j` / `k` / `↑` / `↓` — Navigate (`Enter` / click activates & switches the Main pane; `o` opens in an extra split)
- `n` — `+ New` Start screen · `P` — New Project · `t` — New Thing
- `/` — Filter rail · `s` — Global Search across transcripts
- `p` — Pin / Unpin session · `r` — Rename · `a` — Archive · `d` — Delete (with confirm)
- `L` — Cycle 3-state Things layers (`off` → `doc` → `all`)
- `H` — Home (or Hide/Show selected Thing) · `I` — Inbox · `S` — Settings

### Chat (`com.enkelm.piroam.main`)
- **Compose mode** (default): `Enter` sends (`/compact` supported), `Ctrl+P` opens Model & Thinking picker, `Ctrl+N` opens `+` Add Pane menu (Files, Pi Terminal PTY, Local Shell, Changes, Session Info, Docs), `Ctrl+T` opens a live Pi Roam Terminal below, `Ctrl+F` toggles `steer`/`followUp`, `Ctrl+C` stops run, `Esc` switches to Normal/Scroll mode.
- **Normal mode**: `i` compose, `+` add pane menu, `m` model picker, `w` change folder, `v` cycle transcript detail level (`Answers` / `Standard` / `Thinking` / `Every step`), `j/k` scroll, `Tab` switch subagent, `x` stop, `c` compact, `y` copy transcript.
