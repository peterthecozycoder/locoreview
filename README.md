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
| `:ReviewPR` | Staged and unstaged changes to tracked files against `HEAD` |
| `:ReviewPR origin/main` | Committed changes from the merge base with `origin/main` to `HEAD` |
| `:ReviewSinceLast` | Working tree changes since you marked each file reviewed |
| `:ReviewSinceLast origin/main` | Committed branch changes since you marked each file reviewed |

Replace `origin/main` with your base branch. Both comparisons exclude untracked
files. To include a new file, stage it first and use `:ReviewPR`.

**Try it once.** Press `F`, choose a file and press **Enter**. Press `]c` to reach a
hunk, move onto a code line, then press `c`. Type a comment and press **Ctrl-S**.
Press `K` to read the thread or `M` to mark the file reviewed and move on.

Read the line numbers as **Before → After**. Green `+` and red `−` rows show
additions and removals. Stronger highlights show what changed inside a line.
Trailing whitespace changes are hidden by default. Press `W` to show every
change, again to ignore all whitespace, and once more to return to the default.

### Find a file

Press `F` or click the review progress, open count or high-priority count in the
top bar. The overview shows how many files remain, line changes, and open
comments by priority.

![File overview with seven changed files, two reviewed files and two open comments on query.lua](doc/screenshots/files.png)

- **Tab** cycles through **All**, **Needs review** and **Open comments**.
- `/` filters by part of the full path. Submit an empty filter to clear it.
- `j` and `k` move through the list. **Enter** jumps to the file. `q` or **Esc** closes the list.

Back in the diff, use `[f` and `]f` for file headers or `[c` and `]c` for hunks.
Inside a hunk, `[x` and `]x` reveal up to 10 more lines above or below. A count
sets the number of lines, so `5]x` shows up to five more. Use `go` on a current
line to open its source in a new tab.

Press `?` for [diff shortcuts](doc/guide.md#move-through-a-diff), then **Tab**
for all commands. Press `?` again to return. Use `R` to refresh and `q` to
close the diff. Reopening the same comparison restores your position.

### Add a comment

Press `c` on a code line in the diff. The editor opens in Insert mode with the
original code above **Comment**. Describe the problem, then press **Tab** if you
want to suggest a change.

![New comment on line 4 with the original code, Bug type, high priority and a suggested change](doc/screenshots/add.png)

| In the editor | Action |
| --- | --- |
| **Tab** / **Shift-Tab** | Switch between **Comment** and **Suggested change** |
| `/` | Pick a type in either field. Try `/bu` then **Enter** for Bug, or `/comment` to clear the label |
| **@** | Filter [comment templates](doc/guide.md#comment-templates) as you type. Try `@test`, then **↑** or **↓** and **Enter** |
| **Ctrl-P** | Append a [comment template](doc/guide.md#comment-templates) to your draft |
| **Ctrl-G** | Cycle priority independently of type |
| **Ctrl-T** | Change status when editing an existing comment |
| **Ctrl-S** / **Ctrl-C** | Save from either field or discard the draft |

Press **Esc** then `?` for [editor help](doc/guide.md#in-the-comment-editor).
Press `?` again to close help and `i` to resume typing.

### Track reviewed files

Press `m` to toggle a file’s review mark or `M` to mark it and advance.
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
The second pass shows just the fix for missing options. Press `C` to toggle
compact comment cards.

![Since last review showing one replaced line and two compact comments](doc/screenshots/since.png)

In this view, both `m` and `M` mark and advance. To undo a mark, press `S` for
the full diff, find the file with `F`, and press `m` on its header.
[More about review marks and snapshots](doc/guide.md#track-your-progress)

## Comment from a source file

| Default key | Command | Action |
| --- | --- | --- |
| `<leader>ra` | `:ReviewAdd` | Comment on the current line or a Visual selection |
| `<leader>rv` | `:ReviewShow` | Manage threads on this line |
| `<leader>rl` | `:ReviewList` | Browse repository comments |
| `<leader>rP` | `:ReviewPR` | Open the working tree diff |
| — | `:ReviewToggleSigns` | Show or hide comment signs in source buffers |

## Browse comments

In the diff, press `K` for threads on the current line or `L` for the whole
repository. The repository browser remembers your **Open** or **All** filter.
Press `a` to switch filters or **Enter** to open the selected comment in source.

![Repository browser with two open comments, their suggested changes, priorities and types](doc/screenshots/comments.png)

- In the diff, `[o` and `]o` visit open comments, including multiple comments on one line. In the browser they visit all visible comments.
- In either view, `e` edits, `f` resolves or reopens, and `d` deletes after confirmation.
- Resolved cards shrink to a green check and count. Move onto the marked line to read the thread. Move away to hide it.
- If a comment needs reattachment, move to the replacement line in the diff and press `r`.

[See all thread actions and browser shortcuts](doc/guide.md#in-the-comment-browser)

## Hand comments to an agent

Press `H` in the diff or click **H Handoff** to preview a handoff. Opening the
checklist starts no run. Here, only the missing-options bug is selected, and
the reviewer has asked for a regression test.

![Agent handoff with the bug checked, the question unchecked, and a prompt preview requesting a test](doc/screenshots/handoff.png)

1. Use `j` and `k` to move and **Space** to toggle one open comment. Press `a`
   to select or clear the number shown. This affects open comments in the diff with no
   active run or reply ready for review.
2. Press `i` to add instructions and **Tab** to switch between the checklist
   and prompt. Use `j` and `k` in the preview to scroll.
3. Press `y` to copy the prompt and close, or `q` to cancel. To run an agent
   from Neovim, install and sign in to its CLI first.

**Agents can edit your current checkout.** Check the prompt and permissions
before pressing **Ctrl-R**. With the defaults, you’ll choose an agent. With
one configured agent, **Ctrl-R** starts it directly. An overlapping assignment
requires confirmation.

**Keep iterating.** In the same Neovim instance, each preset resumes its last
successful conversation in this checkout when available. **↩ #12** means
you’ll continue from run 12. Press `n` for a fresh conversation. Each handoff
still gets its own report. The agent label shows the model when known.
[Set default models in your plugin options](doc/guide.md#default-models).

The [preset commands](lua/locoreview/config.lua) give Codex workspace writes
without approval prompts, run Cursor with `--force --trust`, and use
`acceptEdits` for Claude. [Selection rules and follow-ups](doc/guide.md#assign-comments-or-request-another-pass)

These presets trade approval prompts for speed: an agent may change files in the checkout without per-edit review. Use a trusted workspace, check the agent's permissions before starting, and review the resulting diff. Configure more restrictive agent commands if you need approval prompts.

## Monitor agent runs

Press `A` in the diff or run `:ReviewAgents` from another buffer in the checkout.
Press **Enter** on a run for live output or its report. In the comment browser
(`K`), select a thread with a reply and press `A` for the linked run or `T` for
its transcript.

**Press `P` on a run or reply** to inspect the [changes saved for that run](doc/guide.md#monitor-a-run).
The patch compares the checkout at launch and finish. It can include concurrent
edits. Known overlaps are flagged. Runs from before this feature have no patch.

![The saved patch from one agent run adding a fallback for missing options](doc/screenshots/patch.png)

- In live output, move up to pause scrolling and press `G` to catch up. Press `H` to expand or collapse the original handoff.
- In a report, press **Enter** on an entry to jump to its comment or see the saved patch if a newer attempt has replaced it. Use `c` to choose a comment from the run.
- Press `R` to refresh, `s` to stop a supported run after confirmation, or `gR` to prepare a retry for a failed, stopped or interrupted run. Closing Neovim leaves agents running.

<details>
<summary>See the run list, live output and completed report</summary>

![Agent runs grouped by activity and review status](doc/screenshots/runs.png)

![Live output showing a command, patch and test run](doc/screenshots/live.png)

![Completed report showing an addressed comment and the changes saved for that run](doc/screenshots/report.png)

After a run ends, press `t` to switch between the report and transcript or
`r` to inspect raw output. [All run shortcuts](doc/guide.md#monitor-a-run)

</details>

## Verify a fix

Press `gr` or click **ready** in the diff to jump to a reply. Use `[r` and
`]r` to step through ready replies. The sample reply below shows the original
line, the replacement and the check the agent reported.

![Inline reply showing the original options lookup, its replacement and a reported check](doc/screenshots/reply.png)

1. Press `D` on the comment to visit the reported fix, `gl` to choose among
   multiple locations, or `gA` to [compare saved excerpts](doc/guide.md#read-saved-code).
2. Verify the code and reported checks. From the run view, `D` opens the full
   working tree diff and `S` shows changes since review. Both include tracked
   changes from anyone, even if you started with a branch comparison.
3. Press `f` in the diff to resolve the comment. For another pass, press `K`
   then `H` on the open thread, and `i` to explain what remains.

## Storage and configuration

By default, `review.md` lives at the repository root. It can contain code
excerpts, comments, handoff instructions and replies. Inspect it before
deciding whether to commit or ignore it. File snapshots, run patches, logs and cursor
positions stay under `stdpath("state")/locoreview/`.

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
