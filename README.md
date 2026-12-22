# rex-pi-roam

A **1:1 terminal-themed Pi Roam client living natively inside [Rex](https://www.superlogical.com/rex)** using Rex's custom Lua blocks (`rex.block_type` + `rex.tui`), native Rex floating layers (`rex.session.new_layer`), real native Rex terminals (`com.superlogical.terminal.shell`), and file browsers (`com.superlogical.fs.browser`), backed directly by your local Pi Roam server over Chord WebSocket RPC.

- **100% native Rex terminal theme**: uses strictly standard 16 ANSI colors + text attributes (`bold`, `dim`, `italic`, `underline`, `reverse`) — zero hardcoded RGB/hex values, adapting automatically to any light or dark Rex theme.
- **Rich ANSI Markdown transcript**: syntax-styled headings, fenced code blocks, inline code, blockquotes, bullets, right-aligned user bubbles, animated spinners, compact tool-run tickers, and an overflow scrollbar.
- **Interactive `/commands` popup**: typing `/` in the composer opens a bordered, filterable, keyboard- & mouse-selectable command menu directly above the composer.
- **Native Rex floating windows**: Model & Thinking Picker, `+` Add Pane menu, `⌘K`-style Global Search, Context/Cache/Cost Figures, Subagents switcher, and Inbox open as native floating layers over Chat & Rail and restore focus on `Esc`.
- **Native Rex primitives where they shine**:
  - Pi Roam session terminals open as **real Rex terminals** (`com.superlogical.terminal.shell`) attached live to Pi Roam's PTY via `/x/pi.terminals/attach/:session/:terminal` (`bridge/term-attach.mjs`), giving you full libghostty rendering, copy mode, mouse, fonts, and theme.
  - Pi Roam Files opens Rex's **native `com.superlogical.fs.browser`** with Quick Look & drag-and-drop.

## Block Flavors

| Flavor | Role |
| --- | --- |
| `com.enkelm.piroam.rail` | 1:1 Left Rail: `π ● default`, `+ New`, `⌕ Search`, `★ Pinned`, recursive Projects/Sessions tree with relative timestamps & status marks, 3-state `Things` layers (`off` → `doc` → `all`) with category-colored badges, `Archive ›`, and bottom footer (`Home`, `Inbox`, `Things`, `Settings`). |
| `com.enkelm.piroam.main` | 1:1 Main Workspace synced with the Rail: **Chat** (rich ANSI-styled Markdown transcript, right-aligned user bubbles, activity/tool detail levels 1–4, live streaming, interactive `/commands` popup, composer box, live context meter `X/Y`, `CH %`, `$Cost`), **Start Screen**, **Home**, **Settings**, **Inbox**, **Search**, and **Thing Editor**. |
| `com.enkelm.piroam.modal` | Native Rex floating window (`rex.session.new_layer`) for **Model & Thinking Picker**, **`+` Add Pane**, **Global Search**, **Context/Cache/Cost Figures**, **Subagents**, and **Inbox**. |
| `com.enkelm.piroam.changes` | Git Changes & Review Comments (`Vcs` contract): branch, changed files, colorized unified diff viewer, add draft comments & send review to Pi. |
| `com.enkelm.piroam.info` | Session Info / Debug inspector (`Overview`, `Trace`, `Usage`, `Data`). |
| `com.enkelm.piroam.thing` | Standalone Thing Inspector / Editor. |

## Shortcuts

### Global Rex Shortcuts
- `Ctrl+Cmd+R` — Open full 1:1 Pi Roam workspace tab (Left Rail + Main Workspace)
- `Ctrl+Shift+Cmd+R` — Open Pi Roam Left Rail split beside current pane

### Left Rail (`com.enkelm.piroam.rail`)
- `j` / `k` / `↑` / `↓` — Navigate (`Enter` / click activates & switches the Main pane; `o` opens in an extra split)
- `n` — `+ New` Start screen · `P` — New Project · `t` — New Thing
- `/` — Filter rail · `s` — Global Search floating window
- `p` — Pin / Unpin session · `r` — Rename · `a` — Archive · `d` — Delete (with confirm)
- `L` — Cycle 3-state Things layers (`off` → `doc` → `all`)
- `H` — Home (or Hide/Show selected Thing) · `I` — Inbox floating window · `S` — Settings

### Chat (`com.enkelm.piroam.main`)
- **Compose mode** (default): `Enter` sends, `/` opens the interactive `/commands` popup (`↑`/`↓`/`^J`/`^K` move, `Tab` completes, `Enter` executes, `Esc` dismisses), `Ctrl+P` opens Model & Thinking floating picker, `Ctrl+N` opens `+` Add Pane floating menu, `Ctrl+T` opens a live Pi Roam Terminal below, `Ctrl+F` toggles `steer`/`followUp`, `Ctrl+C` stops run, `Esc` switches to Normal/Scroll mode.
- **Normal mode**: `i` compose, `+` add pane floater, `m` model floater, `$` context/cost figures floater, `B` subagents floater, `s` search floater, `I` inbox floater, `w` change folder, `v` cycle transcript detail level (`Answers` / `Standard` / `Thinking` / `Every step`), `j/k`/`^U`/`^D`/`g`/`G` scroll, `Tab` switch subagent, `Q` quote last answer, `W` withdraw queued message, `E` load earlier messages, `x` stop, `c` compact, `y` copy transcript.
