# locoreview

Local code review comments for Neovim. Add a comment where you're reading code,
come back to it later, and keep the conversation in a repository-local Markdown file.
No service, account, or runtime plugin dependency is required.

Requires **Neovim 0.10+** and Git for diff review. Run Neovim from your repository.

## Install

With lazy.nvim:

```lua
{
  "peterthecozycoder/locoreview",
  opts = {},
}
```

Or call `require("locoreview").setup({})` from your configuration.

## Everyday workflow

1. Press `<leader>ra` (`:ReviewAdd`) on a source line or a visual selection.
2. Write your comment in the floating editor. A requested change is optional.
   **Ctrl-S** saves, **Ctrl-G** cycles priority, and **Ctrl-C** cancels.
   Escape returns to normal mode; `q` in normal mode also cancels.
3. Press `<leader>rv` (`:ReviewShow`) to manage comments at the current line,
   or `<leader>rl` (`:ReviewList`) to browse open comments across the repository.
4. In either view, move to a comment and press `e` to edit or `f` to resolve it.
   Press `a` to include resolved comments; `f` reopens a selected resolved comment.

The editor supports multiline text. When editing an existing comment, **Ctrl-T**
cycles its status (`open`, `fixed`, `blocked`, `wontfix`) before saving.
Priority is stored as the existing `severity` field (`low`, `medium`, `high`).
Failed saves keep the draft open. Comments are stored in `review.md`; you decide
whether to commit it or add it to your repository's ignore rules.

## Comment view

Actions apply to the comment under the cursor, including when several comments
share the same source line. The same view opens from `K` in a diff.
The title shows the scope, open/all filter, and comment count.

| Key | Action |
| --- | --- |
| `e` | Edit text, priority, and status in one editor |
| `f` | Resolve an open comment, or reopen a non-open comment |
| `Ctrl-G` | Cycle and save priority immediately |
| `d` | Delete the selected comment after confirmation |
| `Enter` | Go to the source (current-revision comments only) |
| `]c` / `[c` | Next / previous comment, wrapping at the ends |
| `/` | Search with Neovim's normal buffer search |
| `a` | Toggle open/all comments within the current scope |
| `R` | Reload comments and refresh signs and the diff |
| `O` | Open the Markdown review file |
| `Q` | Send the visible comments to quickfix |
| `p` | Pick from the visible comments with an optional picker |
| `S` | Toggle source signs |
| `?` | Show the comment commands panel |
| `q` / `Esc` | Close |

## Review a diff

`:ReviewPR` opens staged and unstaged changes against HEAD. Pass a base explicitly,
for example `:ReviewPR origin/main`, to review committed branch changes against
the merge base. Untracked files are not included in Git's diff.

Press `?` or click **? Commands** at the top of the diff to open the shortcut
reference at the bottom of the view. Press `?`, `Esc`, or `q` to return to
the same line. The comment list has its own `?` reference.

| Key | Action |
| --- | --- |
| `c` | Add a comment on the diff line |
| `K` | Read and manage comments on the diff line |
| `e` / `f` | Edit or resolve/reopen a comment. Choose one when several share the line |
| `r` | Reattach a displaced or legacy comment to the current diff line |
| `L` | Browse repository comments |
| `H` | Select comments for an agent handoff |
| `A` | Browse active and past agent runs for this checkout |
| `]f` / `[f` | Next / previous file |
| `]c` / `[c` | Next / previous hunk |
| `go` | Open the source in a new tab (current-revision lines only) |
| `R` | Refresh |
| `?` | Show the diff commands panel |
| `q` | Close |

Comments appear in boxes below the code. A range has one box at its last visible
line, and its actions work throughout the range. Resolved comments show a summary.

To hand feedback to an agent, press `H` or click **H Agent handoff** at the top
of the diff. Every comment starts checked, including resolved comments and
comments outside the visible hunks. Use `j`/`k` to move, **Space** to toggle a
comment, or `a` to select or clear all. The **Prompt preview** below the
checklist updates with your selection. Press **Tab** to read and scroll it,
and **Tab** again to return to the checklist.

**Ctrl-R Submit** opens the agent picker from either pane. Choose Codex,
Cursor, Claude, or **Custom command…** for a one-off command. Each command
receives the prompt on stdin. Quote arguments that contain spaces. **Ctrl-S** copies the preview
to the clipboard. **Ctrl-C**, `q`, or **Esc** closes the handoff.

New comments save the selected text and up to three nearby lines on each side
in `review.md`. On refresh, locoreview uses that context to follow moved code
and Git-detected renames across commits. Removed-line comments stay on the old
side. Refreshing preserves the original anchor on disk.

**Outside this diff** means the code still exists beyond the visible hunks.
Press `c` on that entry to add another comment or `go` to see the code. **Needs reattachment** means the code changed,
disappeared, or has multiple equally plausible matches. Move to the replacement
diff line and press `r` to attach the comment there, or press `c` on the entry
to add a follow-up using the original anchor. Earlier review files keep
their line-number behavior until you reattach their comments.

After a commit, keep using the same `review.md`. The first comment you save
at the new HEAD starts a commit section. Further comments at that HEAD share
the section, and editing an older comment keeps it in its original section.
Comments created before commit sections were introduced keep their IDs.

### Run a background agent

The built-in presets use these local CLI commands. Install and sign in to the
CLI you want to run.

| Agent | Command |
| --- | --- |
| Codex | `codex -a never exec --trust --sandbox workspace-write --json -` |
| Cursor | `cursor-agent -p --force --trust --output-format stream-json` |
| Claude | `claude -p --permission-mode acceptEdits --verbose --output-format stream-json` |

The Codex preset grants project trust and workspace writes and runs without
approval prompts. Cursor uses its force and trust flags. Claude accepts file
edits according to its `acceptEdits` permission mode.

Setting `agents` replaces the preset list. A single configured agent launches
directly. Use `agents = {}` to enter a command on each handoff. For a custom
command, give the executable and each argument as separate strings.

```lua
require("locoreview").setup({
  agents = {
    { name = "Scout", command = { "my-review-agent" } },
  },
})
```

In `:ReviewPR`, press **H**, select comments, and press **Ctrl-R**. A single
configured agent starts immediately. With multiple agents, choose one from
the menu. The launched command edits the current checkout and receives the
previewed instructions with its agent name and allocated run number. The list
of active assignments is refreshed at launch.

Several runs can work in the same checkout. Each handoff names other active
runs and their comments and files. Agents are asked to recheck the registry
and current source before editing. An exact comment overlap asks for
confirmation. The latest handoff sets `assigned_to` in the review file.
Use `f` in the diff when you want to resolve the comment.

Diff cards show the assignee and a small spinner during an active run.
Press **A** or click **Runs** for the list and latest activity. **Enter** opens
the handoff and live transcript. It shows assistant messages, tool names,
commands, results and errors. Edits with patch hunks or before-and-after text
appear as highlighted diffs. Some events, including Codex file-change events,
only identify the changed paths. Press **D** for the current checkout diff,
which includes tracked changes from all runs and your own edits.
**r** toggles raw output and **q** goes back. Runs continue after closing Neovim.

Run history lives under `stdpath("state")/locoreview/<checkout-key>/`.
The checkout's `active-runs.json` lists current work. Each
`runs/<id>/` directory holds `run.json`, `prompt.md`, raw `output.log`, and
a readable `transcript.log` for new runs. From that directory,
`tail -f transcript.log` follows the formatted output in a terminal.
Neovim sessions opened in the same checkout share this history.

## Commands

Only four global commands and four normal-mode shortcuts are installed:

| Command | Default key | Purpose |
| --- | --- | --- |
| `[range]ReviewAdd` | `<leader>ra` (normal or visual) | Add a comment |
| `ReviewShow` | `<leader>rv` | Manage comments at the source line |
| `ReviewList` | `<leader>rl` | Browse and manage repository comments |
| `ReviewPR [base_ref]` | `<leader>rP` | Browse a diff |

For example, `:10,15ReviewAdd` comments on lines 10–15. Management actions and
navigation live inside the views rather than in global commands or mappings.

## Configuration

```lua
require("locoreview").setup({
  review_file = "review.md",
  default_severity = "medium", -- low, medium, high
  default_author = nil,
  base_branch = nil,           -- auto-detect for diff_only
  diff_only = false,
  signs = { enabled = true, priority = 20 },
  picker = { enabled = true, backend = "auto" },
  keymaps = true,              -- false, or overrides such as { add = "<leader>ca" }
})
```

The picker tries Telescope, fzf-lua, Snacks, then Neovim's built-in selection UI.
Use `backend = "none"` for the built-in UI. All integrations are optional.

## Upgrading from an earlier version

The interface has changed: use `:ReviewShow` and `:ReviewList` to manage comments,
and `:ReviewPR` to review diffs. Existing review files remain readable. See
`:help locoreview` for the current commands and configuration.

## Development

Production code lives in `lua/locoreview`: parsing and formatting, persistence,
commands, comment UI, and diff rendering are separate modules. Tests run in isolated
Neovim processes, with real editor tests for the composer, diff view, and file saves.

```sh
git clone --depth 1 https://github.com/nvim-lua/plenary.nvim .deps/plenary.nvim
make test
```

Plenary is a test-only dependency. Set `PLENARY_PATH` to use an existing checkout.
CI runs the same test command. See `:help locoreview` for the command reference.
