# LocoReview

Review Git diffs in Neovim, leave inline comments, and see what changed since
your last pass. LocoReview saves the discussion in `review.md` in your checkout.
You can work through it yourself or hand selected comments to a local coding agent.

[Install](#install) · [PR review](#review-a-diff) · [Changed files](#find-a-file) · [Add a comment](#add-a-comment) · [Agent handoff](#hand-comments-to-an-agent) · [User guide](doc/guide.md)

![PR review in Neovim with a high-priority bug and a question attached to two lines of a Lua diff](doc/screenshots/diff.png)

## Install

You need Neovim 0.10+ and Git. With lazy.nvim, add this plugin spec.

```lua
{
  "peterthecozycoder/locoreview",
  opts = {},
}
```

With another plugin manager, call `require("locoreview").setup({})` after loading
the plugin. Start Neovim inside your Git checkout. Agent CLIs are optional.

## Review a diff

Check out the branch you want to review and save your edits. Choose a comparison.

| Command | What you’ll see |
| --- | --- |
| `:ReviewPR` | Staged and unstaged changes against `HEAD`, including new non-ignored files |
| `:ReviewPR origin/main` | Committed changes from the merge base with `origin/main` to `HEAD` |
| `:ReviewSinceLast` | Working tree changes since you marked each file reviewed |
| `:ReviewSinceLast origin/main` | Committed branch changes since you marked each file reviewed |

Replace `origin/main` with your base branch. Branch comparisons end at `HEAD`.
Use plain `:ReviewPR` for local changes. You can review new files before staging them.

**Try it once.** Press `F`, choose a file and press **Enter**. Press `]c` to reach a
hunk, move onto a code line, then press `c`. Type a comment and press **Ctrl-S**.
Press `m` to mark the file reviewed. Use `]u` to find the next file that needs review.

Read the line numbers as **Before → After**. Green `+` and red `−` rows show
additions and removals. Stronger highlights show what changed inside a line.
Trailing whitespace changes are hidden by default. Press `W` to show every
change, again to ignore all whitespace, and once more to return to the default.

### Find a file

Press `F` to open **Files**. **Tab** switches between **Files** and **Comments**.
You can also click review progress or a comment count in the top bar to open that tab.

![File overview with seven changed files, two reviewed files and two open comments on query.lua](doc/screenshots/files.png)

- `f` cycles through **All**, **Needs review** and **Open comments**.
- `/` filters by part of the full path. Submit an empty filter to clear it.
- `m` marks the selected file reviewed. Press it again to unmark the file.
- `j` and `k` move through the list. **Enter** jumps to the file. `q` or **Esc** closes the list.

Back in the diff, use `[f` and `]f` for file headers or `[c` and `]c` for hunks.
Inside a hunk, `[x` and `]x` reveal up to 10 more lines above or below. A count
sets the number of lines, so `5]x` shows up to five more. Use `go` on a current
line to open its source in a new tab.

Press `?` for [diff shortcuts](doc/guide.md#move-through-a-diff), then **Tab**
for all commands. The diff refreshes automatically after saves, when you
return to the review tab and when an agent finishes. Press `q` to close.
Reopening the same comparison restores your position.

### Add a comment

Press `c` on a code line in the diff. Write the problem and any proposed fix
in one comment. Press **Tab** to switch the comment type and **Ctrl-S** to save.

![A single comment on line 4 with the original code, Bug type and high priority](doc/screenshots/add.png)

| In the editor | Action |
| --- | --- |
| **Tab** | Switch type. Cycle back to Comment to clear the label |
| `p` in Normal mode or **Ctrl-P** in Insert mode | Cycle priority |
| **@** | Find a [comment template](doc/guide.md#comment-templates). Try `@test`, then **↑** or **↓** and **Enter** |
| **/** | Insert a [diagnostic](doc/guide.md#diagnostics) in a new comment. Type `/dia` and press **Enter** |
| **Ctrl-S** / **Ctrl-C** | Save or discard the draft |

### Track reviewed files

Press `m` in the diff or Files to toggle a file’s review mark.
Use `[u` and `]u` to skip reviewed files. **Marking a file leaves its comments
open.** In the full diff, reviewed files fold by default and expand again if
a refresh detects changes. Look for a green **✓ Reviewed** or **↻ Changed since review**
beside the filename. Open and high-priority counts stay visible when folded.

Marks persist across commits on the same branch. Run `:ReviewReset` in the
diff to clear marks and snapshots for the current comparison after confirmation.
Your comments stay in place.

### Review changes since your last pass

Press `S` to switch between the full diff and **Since last review**. Each view
remembers your place. Unreviewed files show their full patch. Changed files
show only edits since you marked them. Reviewed files stay hidden.

In the example below, the first pass covered the entire search function.
The second pass shows just the fix for missing options. Comments stay compact
until you pause on their line.

![Since last review showing one replaced line and two compact comments](doc/screenshots/since.png)

In this view, `m` hides the file you just reviewed. To undo a mark, press `S` for
the full diff, find the file with `F`, and press `m` on its header.
[More about review marks and snapshots](doc/guide.md#track-your-progress)

## Comment from a source file

Open comments on files without a patch appear after the changed files under
**Unchanged**. Nearby comments share a source excerpt. Use `[x` and `]x` to
expand it. These files are excluded from review progress.

| Default key | Command | Action |
| --- | --- | --- |
| `<leader>ra` | `:ReviewAdd` | Comment on the current line or a Visual selection |
| `<leader>rv` | `:ReviewShow` | Jump to a comment on this line in the review |
| `<leader>rl` | `:ReviewList` | Browse repository comments |
| `<leader>rP` | `:ReviewPR` | Open the working tree diff |
| — | `:ReviewToggleSigns` | Show or hide comment signs in source buffers |

## Browse comments

In the diff, press `F` then **Tab** for **Comments**. Press `f` to switch between
**Open** and **All**. Use `/` to search and **Enter** to jump to the selected
comment, even when several comments share a line. Long paths shorten in the
middle. Move onto a row to see the full path and comment details.

**Comments** and **Handoff** use the diff’s starting commit as their cutoff.
Use `:ReviewPR HEAD~1` to include threads from the previous commit.
From a source file, `:ReviewList` opens the full history. **Tab** switches
between **Open** and **All** there.

![Comments with priority, location and a short preview](doc/screenshots/comments.png)

In the diff, use `[o` and `]o` to visit open comments. Press **Enter** to
expand earlier replies, `e` to edit, `f` to resolve or reopen, and `d` to
delete after confirmation. Pause on a green check to preview a resolved
comment. Press `r` to reply inline and **Ctrl-S** to save.

[More about comments](doc/guide.md#work-with-comments)

## Hand comments to an agent

Press `H` in the diff or click **H Handoff** to preview a handoff. Opening the
checklist starts no run. Here, only the missing-options bug is selected, and
the reviewer has asked for a regression test.

![Agent handoff with the bug checked, the question unchecked, and a prompt preview requesting a test](doc/screenshots/handoff.png)

1. Use `j` and `k` to move and **Space** to toggle one open comment. Press `a`
   to select or clear all outstanding comments. The list includes new feedback,
   reopened requests and retries. Closed, running and answered threads stay out.
2. Press `i` for optional instructions shared by the whole run and **Tab** to switch between the checklist
   and full prompt. The short preview follows the highlighted comment.
   Use `j` and `k` in the full prompt to scroll.
3. Press `y` to copy the prompt and close, or `q` to cancel. To run an agent
   from Neovim, install and sign in to its CLI first.

**Agents can edit your current checkout.** Check the prompt and permissions
before launching. With a preset configured, **Ctrl-R** opens **Agents**.
Use **Tab** to cycle through **Agents**, **Models** and **Sessions**, or press
`s` to jump to **Sessions**. Move with `j` and `k`. **Enter** on a model or
conversation returns to **Agents**. **Enter** on an agent opens **Models**.
Press **Ctrl-R** inside the picker to run.
An overlapping assignment requires confirmation.

**Keep iterating.** In the same Neovim instance, each preset resumes its last
successful conversation in this checkout when available. **↩ #12** means
you’ll continue from run 12. Press `n` for a fresh conversation or use
**Sessions** to resume an older conversation, even after restarting Neovim.
Each handoff gets its own report. A model choice applies to this launch only.
[Set default models in your plugin options](doc/guide.md#default-models).

The [preset commands](lua/locoreview/config.lua) give Codex workspace writes
without approval prompts, run Cursor with `--force --trust`, and use
`acceptEdits` for Claude. [Selection rules and follow-ups](doc/guide.md#assign-comments-or-request-another-pass)

These presets trade approval prompts for speed: an agent may change files in the checkout without per-edit review. Use a trusted workspace, check the agent's permissions before starting, and review the resulting diff. Configure more restrictive agent commands if you need approval prompts.

## Monitor agent runs

Press `A` in the diff or run `:ReviewAgents` from another buffer in the checkout.
Press **Enter** to open live output or the finished report. On a report entry,
**Enter** jumps to the comment in the review. Press `q` to go back.

![Agent runs grouped by activity and review status](doc/screenshots/runs.png)

Use `t` to switch between a finished report and its transcript. To stop a
supported run, press `s` and confirm. Closing Neovim leaves agents running.
[More about agent runs](doc/guide.md#monitor-a-run)

## Verify a fix

In the review, press `gr` or click **ready** to jump to a reply. Use `[r`
and `]r` to step through replies. Press **Enter** to read earlier attempts.

![Inline reply showing the original options lookup and a reported check](doc/screenshots/reply.png)

Press `S` in the main review to compare against your last review marks.
This includes everyone’s changes since you marked each file, even across
multiple agent sessions. Verify the code and reported checks, then press `f`
to resolve or `r` to reply. Use `H` to send the next handoff.

## Storage and configuration

By default, `review.md` lives at the repository root. It can contain code
excerpts, comments, handoff instructions and replies. Inspect it before
deciding whether to commit or ignore it. File snapshots, logs and cursor
positions stay under `stdpath("state")/locoreview/`. Completed logs are
automatically limited to 256 MiB per checkout by default. Reports and
conversation references remain available after log removal.

Set `collapse_reviewed = false` to keep reviewed files expanded or
choose a whitespace default with `ignore_whitespace`. Use `"trailing"` (default),
`false` for exact changes or `true` for Git’s `-w`. The last option can hide
meaningful changes to indentation and spaces in strings.

[Configuration](doc/guide.md#configure-locoreview) · [Custom templates](doc/guide.md#comment-templates) · [Custom agents](doc/guide.md#custom-agents) · [Troubleshooting](doc/guide.md#troubleshooting)

## Development

The tests use Plenary. To reproduce the CI setup, install StyLua 2.4.1 and
Luacheck 1.2.0 on your PATH and check out the same Plenary revision.

```sh
git clone https://github.com/nvim-lua/plenary.nvim .deps/plenary.nvim
git -C .deps/plenary.nvim checkout 74b06c6c75e4eeb3108ec01852001636d85a932b
make check
```

`make check` verifies formatting, runs Luacheck, and runs the tests without
rewriting source files. Use `make format` to apply formatting, `make lint` for
Luacheck alone, or `make test` for the headless suite. To reuse an existing
Plenary checkout, pass `PLENARY_PATH=/path/to/plenary.nvim` to Make.

CI runs the suite on Neovim 0.10.0 and the latest stable release.
