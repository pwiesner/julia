# Julia

> [!NOTE]  
> This project is vibe coded the whole way down. It was created for fun and is not something i'm taking seriously.

- [Overview](#overview)
- [Install](#install)
- [The Palette](#the-palette)
  - [Windows](#windows)
  - [Sessions and Commands](#sessions-and-commands)
  - [Agents, Tidy and Rename](#agents-tidy-and-rename)
- [The Status Line](#the-status-line)
  - [What Julia Writes](#what-julia-writes)
  - [Showing It](#showing-it)
- [How Julia Knows](#how-julia-knows)
  - [Agent State](#agent-state)
  - [Going Cold, Cold and Compacted](#going-cold-cold-and-compacted)
  - [Where You Have Been](#where-you-have-been)
- [Notifications](#notifications)
- [Appearance](#appearance)
- [Prerequisites](#prerequisites)
- [Tasks](#tasks)
- [Keymap](#keymap)

## Overview

Julia is a command palette and a status line for tmux on macOS. I have a sprawl of tmux windows, most of them with a Claude Code agent in them, and I could never remember where anything was or which one was waiting on me. Julia knows what each window is for and what its agent is doing, and gets me to the one that needs me.

![Julia's palette: windows, sessions and commands on the left, a live preview of the selected window on the right](docs/images/palette.svg)

## Install

1. Download `Julia.zip` from the [latest release](https://github.com/pwiesner/julia/releases).
2. Unzip it and drag `Julia.app` into `/Applications`.
3. Open it. Julia lives in the menu bar.

Releases are signed and notarized, so macOS opens them without complaint.

Julia needs macOS 14 and tmux. Everything else under [Prerequisites](#prerequisites) is optional, and Settings ▸ Health says what is missing and what you lose without it.

## The Palette

Press ⇧⌘C from anywhere to open the palette, type to narrow it down, and press Return to go.

Julia has two global hotkeys, and both can be changed in Settings ▸ Keyboard Shortcuts:

| Hotkey | What it does |
|---|---|
| ⇧⌘C | Open or close the palette |
| ⌥⌘J | Jump straight to the agent that has waited on you longest, without opening the palette. Press it again for the next one |

### Windows

Windows come first, most recently used at the top. The window you were in before this one is already selected, so ⇧⌘C then Return works like alt-tab. ⌘1 to ⌘9 jump straight to a row.

![One palette row with its five parts numbered and named](docs/images/palette-row.svg)

| | Part | What it shows |
|---|---|---|
| 1 | Agent&nbsp;state | What the agent in the window is doing. The marks and colors are the same ones the status line uses |
| 2 | Window | `0:2` is session `0`, window 2. After that comes the window's name. If you never named it, Julia uses its project folder with a slash on the end (`docs/`) |
| 3 | Project&nbsp;and&nbsp;branch | The folder the window is in, and its git branch |
| 4 | What&nbsp;it&nbsp;is&nbsp;asking,&nbsp;or&nbsp;doing | One line, whichever matters most right now. The agent's question if it asked one, then Claude's own summary of the task, then your last prompt, then the running command |
| 5 | Last&nbsp;activity&nbsp;and&nbsp;context&nbsp;size | How long ago the agent asked or finished, and how much context it is holding. A cold agent shows what a reply would re-cache |

A window is found by its name, folder, branch or running command, so typing a ticket number finds its window. The selected window's pane is shown live on the right, so you can watch an agent think before you commit to the jump. ⌘P opens the selected branch's pull request.

### Sessions and Commands

Sessions come under the windows, and commands under those. A command is a single line in blue with what to type for it on the right, so it never reads as one more place to go.

| Type | What it does |
|---|---|
| `<session>:` | Show only that session's windows |
| `new <name>` | Create a session |
| `window` | New window in the current session |
| `rename <old> to <new>` | Rename a session |
| `move <session>` | Move the current window to another session |
| `kill <name>` | Kill a session |
| `tidy` | Open the tidy screen |

Typing a name that isn't a session offers to create one, but only on ⇧Return. Plain Return never creates anything. That rule exists because of a graveyard of sessions named `13`.

### Agents, Tidy and Rename

- **Agents** (Tab): The same windows sorted by what they need. Needs permission first, then needs you, then working, then idle.
- **Tidy** (type `tidy`): Idle agents and stale windows in one list. ⇧⌘W asks the selected agent to wrap up gracefully. ⌘K kills the selected window, here and only here.
- **Rename** (⌘R): Renames the window you are in. Julia suggests names from what it already knows, like Claude's task title, the worktree note and the branch. "Ask Claude" gets three more, and you can always type your own.

## The Status Line

The palette only helps when you open it. The status line is always there, so Julia also keeps tmux told about every window.

![A tmux status line showing Julia's marks and field colors](docs/images/status-line.svg)

### What Julia Writes

Julia sets these tmux user options and keeps them current. That is all it does. Nothing changes on screen until your own status formats mention them, so how any of it looks stays with your tmux theme.

| Option | Value |
|---|---|
| `@julia_name` | The name the palette shows for the window |
| `@julia_mark` | `✻` working, `?` asked you something, `!` needs permission, `✓` finished and unread. Empty for everything else |
| `@julia_next` | `1` on the window the jump hotkey would go to |
| `@julia_cache` | `1` while the prompt cache is within 10 minutes of going cold |
| `@julia_cold` | `1` when the cache is cold and a reply would re-cache 50,000 tokens or more |
| `@julia_compacted` | `1` when Claude Code compacted the conversation by itself since your last prompt |
| `@julia_go` | The question the next agent asked. Names the window too when it is in another session |

All of them are set on each window, except `@julia_go`, which is set once for the whole tmux server.

### Showing It

The smallest setup that shows the name, the mark and the question:

```tmux
set -g window-status-format " #I #{?@julia_mark,#{@julia_mark} ,}#{?@julia_name,#{@julia_name},#W} "
set -g window-status-current-format " #I #{?@julia_mark,#{@julia_mark} ,}#{?@julia_name,#{@julia_name},#W} * "
set -g status-right "#{?@julia_go, #{@julia_go} ,}"
```

For the field colors, use this wherever your format sets a window's background:

```tmux
#[bg=#{?@julia_cache,magenta,#{?@julia_cold,##d08770,#{?@julia_compacted,##7b88a1,brightblack}}}]
```

> [!WARNING]
> Hex colors need tmux to know the terminal draws 24-bit color. Without it tmux rounds to the nearest of 256, and slate comes out lavender. If your terminal reports `xterm-256color`, add `set -as terminal-features ",xterm-256color:RGB"` and reattach.

## How Julia Knows

### Agent State

With [beeper](https://github.com/pwiesner/beeper) installed, state comes straight from Claude Code's own hooks and is matched to a window by its pane. Without it, Julia reads the bottom of each pane and works it out from what is on screen. That works, but it is a guess, and it breaks whenever Claude Code changes how its screen looks.

### Going Cold, Cold and Compacted

Claude Code keeps a conversation cached for an hour (or five minutes) after the last request. Reply after that and the whole conversation is written to the cache again, which on a long thread costs what dozens of warm turns do.

| State | What a reply costs | Field |
|---|---|---|
| Going&nbsp;cold | Nothing extra, if you reply in the next 10 minutes | <img src="docs/images/field-purple.svg" alt="Purple" height="26"> |
| Cold | A full re-cache. Only flagged at 50,000 tokens or more | <img src="docs/images/field-orange.svg" alt="Orange" height="26"> |
| Compacted | Little. Claude is now working from a summary, and there is nothing to be done about it | <img src="docs/images/field-slate.svg" alt="Slate" height="26"> |

Only Claude Code's status line is told when a cache expires, so the status line script has to pass it on. Julia reads one small file per session from `~/.local/state/julia/prompt-cache/`. Add this to your status line script:

```bash
input=$(cat)
IFS=$'\t' read -r id expires warm tokens < <(jq -r '[.session_id, .prompt_cache.expires_at, .prompt_cache.warm, (.prompt_cache.recache_tokens_if_cold // 0)] | @tsv' <<<"$input")
dir="$HOME/.local/state/julia/prompt-cache"
mkdir -p "$dir" && printf '%s %s %s\n' "$expires" "$warm" "$tokens" > "$dir/$id"
```

Julia matches a file to a window through beeper, so this needs beeper too. Without the file a window is simply never purple or orange.

Compaction needs beeper as well, since that is how Julia finds a session's transcript, but nothing else. Claude Code marks a compaction in the transcript and says who asked for it. One you ran yourself with `/compact` is not flagged, and the flag clears with your next prompt.

### Where You Have Been

The order of the window list learns from your jumps. Julia sees the ones made through the palette. To learn from plain tmux switches as well, it needs two tmux hooks that log each switch to `~/.local/state/julia/visits.log`. Settings ▸ Health has a button to install them. Julia never installs them by itself, because tmux users are prickly about that sort of thing (I am one).

## Notifications

The menu bar icon counts the agents waiting that you haven't looked at yet, and its menu lists them. ⌥⌘J jumps to the one that has waited longest, and pressing it again goes to the next.

- **Notify when agents wait**: Off, Permission requests (the default) or All waits. The banner carries the agent's actual question, and clicking it jumps there.
- **Nudge**: An agent asking in the window you are already in doesn't banner straight away. If the question is still unanswered after a minute it does. 30 seconds, 2 minutes, 5 minutes and Never are the other choices.
- **Going cold**: One banner per window, five minutes before its cache expires. It is sent in every mode but Off.

Being in a window only counts as seeing it while the terminal is the front app. Behind a browser, you get the banner.

## Appearance

Settings ▸ Appearance picks Light, Dark or System for the palette and Settings together. It starts on Dark, since the palette floats over terminals and terminals live in the dark.

It also picks a theme. System keeps the Mac's own colors. Nord puts the palette on Polar Night, and its state colors match the status line above.

## Prerequisites

Settings ▸ Health checks the runtime ones and says what each is doing for you.

**Runtime**

| Tool | Why | Install |
|---|---|---|
| `tmux` | Required. Julia has nothing to show without it | `brew install tmux` |
| `beeper` | Exact agent state from Claude Code's hooks, and the going cold, cold and compacted fields | See the [beeper](https://github.com/pwiesner/beeper) README |
| `gh` | Finds the selected branch's pull request for ⌘P | `brew install gh`, then `gh auth login` |
| `claude` | The "Ask Claude" row when renaming | Already there if you use Claude Code |

**Build only**

| Tool | Why | Install |
|---|---|---|
| Xcode 16 or later | Builds the app | App Store |
| `task` | Runs the Taskfile | `brew install go-task` |
| `xcbeautify` | Readable `xcodebuild` output | `brew install xcbeautify` |
| beeper's source | Julia builds against it as a local package, so it has to be checked out next to this repo at `../beeper` | `git clone https://github.com/pwiesner/beeper ../beeper` |

## Tasks

| Command | What it does |
|---|---|
| `task` / `task run` | Build, install to `/Applications` and launch |
| `task build` | Build to `./build` |
| `task install` | Build and copy to `/Applications` |
| `task release` | Developer ID-sign, notarize and staple `build/Julia.zip` |
| `task clean` | Remove `./build` |

## Keymap

⌘/ shows this in the app, with your own hotkeys if you changed them.

| Chord | Where | Action |
|---|---|---|
| ⇧⌘C | Anywhere | Toggle the palette |
| ⌥⌘J | Anywhere | Jump to the longest-waiting agent. Press again for the next |
| ↑ ↓ ↩ | Palette | Select and switch |
| ⇧↩ | Palette | Create a session named after what you typed |
| ⌘1–9 | Palette | Go to row 1 to 9 |
| ⇥ | Palette | Flip between windows and agents |
| ⌘B | Palette | Toggle the sessions sidebar |
| ⌘P | Palette | Open the selected branch's pull request |
| ⌘R | Palette | Rename the window you are in |
| ⇧⌘W | Palette, Tidy | Ask the selected agent to wrap up |
| ⌘K | Tidy | Kill the selected window |
| ⌘/ | Palette | The keymap |
| ⇧⇧ then `w` `a` `t` `/` | Palette | Windows, agents, tidy, keymap. Double-tap Shift, then the letter |
| esc | Palette | Close, or back to windows from another screen |
