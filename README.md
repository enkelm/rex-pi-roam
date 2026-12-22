# rex-pi-roam

A **1:1 terminal-themed Pi Roam client living natively inside [Rex](https://www.superlogical.com/rex)** using Rex's custom Lua blocks (`rex.block_type` + `rex.tui`), native Rex floating layers (`rex.session.new_layer`), real native Rex terminals (`com.superlogical.terminal.shell`), and file browsers (`com.superlogical.fs.browser`), backed directly by your local Pi Roam server over Chord WebSocket RPC.

- **100% native Rex terminal theme**: uses strictly standard 16 ANSI colors + text attributes (`bold`, `dim`, `italic`, `underline`, `reverse`) — zero hardcoded RGB/hex values, adapting automatically to any light or dark Rex theme.
- **Rich ANSI Markdown transcript**: syntax-styled headings, fenced code blocks, inline code, blockquotes, bullets, right-aligned user bubbles, animated spinners, compact tool-run tickers, and an overflow scrollbar.
- **Interactive `/commands` & `@mentions` popups**: typing `/` opens a filterable command menu (`/steps`, `/folder`, `/plugins`, `/model`, `/compact`, …); typing `@` opens a live mentions autocomplete popup combining Things, Sessions, Projects, and debounced `Files.search` results, submitting structured Pi Roam `MentionPart`s with a composer `@N` badge.
- **Native Rex floating windows**: Model & Thinking Picker, `+` Add Pane menu, **Steps Inspector** (with `pi.tool-result`, `codemode` scripts & nested calls, diagnostics, and live nested tools), **Working Folder & Machine Location Picker**, **Rail `⋯` Action Menu** (with Move to project/workspace), **Plugins Manager** (`ControlPlugins`), `⌘K`-style Global Search, Context/Cache/Cost Figures, Subagents switcher, and Inbox open as native floating layers over Chat & Rail and restore focus on `Esc`.
- **Native Rex primitives where they shine**:
  - Pi Roam session terminals open as **real Rex terminals** (`com.superlogical.terminal.shell`) attached live to Pi Roam's PTY via `/x/pi.terminals/attach/:session/:terminal` (`bridge/term-attach.mjs`), giving you full libghostty rendering, copy mode, mouse, fonts, and theme.
  - Pressing `E` on a Markdown Document or Instructions Thing opens it in **Neovim** inside a native Rex terminal split with live auto-sync back to Pi Roam on every `:w`.
  - Pi Roam Files opens Rex's **native `com.superlogical.fs.browser`** with Quick Look & drag-and-drop.
- **Per-session composer draft persistence** & **interactive Session Defaults** (`pi.sessions.defaults` inline editor for Default Model, Shared toggle, and Default Folder).

## Block Flavors

| Flavor | Role |
| --- | --- |
| `com.enkelm.piroam.rail` | 1:1 Left Rail: `π ● default`, `+ New`, `⌕ Search`, `★ Pinned`, recursive Projects/Sessions tree with relative timestamps & status marks, 3-state `Things` layers (`off` → `doc` → `all`) with category-colored badges, `.` context menu (with Move), `X` Plugins Manager, `Archive ›`, and bottom footer (`Home`, `Inbox`, `Things`, `Settings`). |
| `com.enkelm.piroam.main` | 1:1 Main Workspace synced with the Rail: **Chat** (rich ANSI-styled Markdown transcript, right-aligned user bubbles, activity/tool detail levels 1–4, live streaming + nested tools, interactive `/commands` & `@mentions` popups, per-session drafts, composer box, live context meter `X/Y`, `CH %`, `$Cost`), **Start Screen**, **Home**, **Settings**, **Inbox**, **Search**, and **Thing Editor** (including interactive Session Defaults and live Neovim sync). |
| `com.enkelm.piroam.modal` | Native Rex floating window (`rex.session.new_layer`) for **Model & Thinking Picker**, **Steps Inspector**, **Location Picker**, **Plugins Manager**, **Rail `⋯` Action Menu**, **`+` Add Pane**, **Global Search**, **Context/Cache/Cost Figures**, **Subagents**, and **Inbox**. |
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
- `p` — Pin / Unpin session · `r` — Rename · `a` — Archive · `d` — Delete (with confirm) · `.` — `⋯` Action Menu (Move, Rename, Archive, Delete, …)
- `L` — Cycle 3-state Things layers (`off` → `doc` → `all`)
- `H` — Home (or Hide/Show selected Thing) · `I` — Inbox floating window · `S` — Settings · `X` — Plugins Manager floating window

### Chat (`com.enkelm.piroam.main`)
- **Compose mode** (default): `Enter` sends (with structured `@mention` parts), `/` opens the interactive `/commands` popup (`/steps`, `/folder`, `/plugins`, `/model`, `/compact`, …), `@` opens the live `@mentions` popup (`↑`/`↓`/`^J`/`^K` move, `Tab`/`Enter` insert, `Esc` dismisses), `Ctrl+P` opens Model & Thinking floating picker, `Ctrl+W` opens Location Picker floater, `Ctrl+N` opens `+` Add Pane floating menu, `Ctrl+T` opens a live Pi Roam Terminal below, `Ctrl+F` toggles `steer`/`followUp`, `Ctrl+C` stops run, `Esc` switches to Normal/Scroll mode.
- **Normal mode**: `i` compose, `+` add pane floater, `S` steps inspector floater, `m` model floater, `w` location picker floater, `$` context/cost figures floater, `B` subagents floater, `s` search floater, `I` inbox floater, `v` cycle transcript detail level (`Answers` / `Standard` / `Thinking` / `Every step`), `j/k`/`^U`/`^D`/`g`/`G` scroll, `Tab` switch subagent, `Q` quote last answer, `W` withdraw queued message, `E` load earlier messages, `x` stop, `c` compact, `y` copy transcript.

### Things & Session Defaults (`com.enkelm.piroam.main` / `com.enkelm.piroam.thing`)
- `E` on Markdown Documents & Instructions — Open in Neovim split with live auto-sync on `:w`
- `Space` / `Enter` on `pi.sessions.defaults` — Edit Default Model (Model Picker floater), toggle Shared, or pick Default Folder (Location Picker floater)
