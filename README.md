# locoreview

Review Git diffs in Neovim, leave comments on code, and track fixes in `review.md`.
Work through comments yourself or send them to a local agent and review its replies inline.

[First review](doc/guide.md#your-first-review) · [Shortcut guide](doc/guide.md) · [Configuration](doc/guide.md#configure-locoreview) · [Troubleshooting](doc/guide.md#troubleshooting)

![Neovim diff with two review comments about missing options and blank search queries](doc/screenshots/diff.png)

## Install

Use Neovim 0.10+ and Git. Add this plugin spec to lazy.nvim.

```lua
{
  "peterthecozycoder/locoreview",
  opts = {},
}
```

With another plugin manager, call `require("locoreview").setup({})` after loading the plugin.
Start Neovim in your repository. Agents are optional.

## Review a diff

1. Run `:ReviewPR` for staged and unstaged changes against HEAD, or
   `:ReviewPR origin/main` for committed branch changes since the merge base.
   Both exclude untracked files.
2. Press `F` for the review overview. Use **Tab** to filter files, `/` to narrow
   by path, and **Enter** to jump. Use `[f` and `]f` for
   previous and next file headers, or `[c` and `]c` for hunks.
   Inside a hunk, press `[x` for 10 more lines above or `]x` for 10 below.
   A count sets the number of lines, so `5]x` shows up to five more.
3. Press `c` on a line and describe the issue. **Tab** switches to the optional
   requested change. Use **Ctrl-L** to label the comment or **Ctrl-P** to
   [insert a template](doc/guide.md#comment-templates).
   **Ctrl-G** cycles priority, **Ctrl-S** saves, and **Ctrl-C** cancels.
   For [editor shortcuts](doc/guide.md#in-the-comment-editor), press **Esc** then `?`.
   Press `?` again to close help and `i` to resume typing.
4. Jump between open comments with `]o` and `[o`. Press `K` to read the thread,
   `e` to edit, `f` to resolve or reopen, or `d` to delete after confirmation.
   Press `C` to collapse other cards.

Press `?` for essential shortcuts and **Tab** for more commands. Use `j` and `k`
to scroll. Press `?` again to return to the diff.

![Diff help with paired navigation keys and grouped review, comment, agent and view actions](doc/screenshots/help.png)

Navigation wraps at both ends. If several comments share a line, `]o` visits
each one and moves it closest to the code. Press `r` on a replacement line
to reattach a displaced comment. Press `R` to refresh or `q` to close.
Reopening the same diff restores your position.

### Track reviewed files

Press `m` on a file to mark it reviewed or undo the mark. Press `M` to mark it
and jump to the next file needing review. Use `]u` and `[u` to skip reviewed files.

In the full diff, reviewed files fold down to their headers by default.
Press `m` on a reviewed header to undo the mark and expand the patch.
Files expand automatically when a refresh detects changes.
Set `collapse_reviewed = false` in `setup()` to keep reviewed files expanded.

Click the reviewed count in the winbar or press `F` to see how many files
remain, lines added and removed, and open comments by priority. Filter to
**Needs review** to skip reviewed files or **Open comments** to revisit them.

![Review overview with file status, line counts and open comments](doc/screenshots/files.png)

Marks leave comments open. They persist across commits on the same branch.
Neovim stores a private copy of each marked version under
`stdpath("state")/locoreview/`. Run `:ReviewReset` in the diff to clear the
marks and snapshots for this checkout, review file, branch, and comparison.

### Review changes since your last pass

Run `:ReviewSinceLast` for the working tree or `:ReviewSinceLast origin/main`
for committed branch changes. Press `S` in the diff to switch between the full
comparison and changes since review. Each view remembers your place.

- **Unreviewed** files show their full patch. This is what you see on the first pass.
- **Changed** files show edits since you last marked each file, including
  reversals that disappeared from the full diff.
- **Reviewed** files stay hidden. Both `m` and `M` mark and advance here.
  To undo, press `S` for the full diff, `F` to find the file, `m` to unmark it,
  then `S` to return.

For example, mark a timeout change from `1000` to `5000`. If someone later
sets it to `config.timeout`, press `R` to see `5000` replaced by `config.timeout`.
Press `go` on a removed snapshot line to preview it. Leave comments on a nearby
current line so others can find them without your private snapshot.

## Comment from a source file

| Default key | Command | Action |
| --- | --- | --- |
| `<leader>ra` | `:ReviewAdd` | Comment on the current line or visual selection |
| `<leader>rv` | `:ReviewShow` | Manage comments on this line |
| `<leader>rl` | `:ReviewList` | Browse repository comments |
| `<leader>rP` | `:ReviewPR` | Open the diff |

## Browse comments

Use `K` in the diff or `:ReviewShow` in source to read every thread on a line.
For the whole repository, press `L` in the diff or run `:ReviewList`. The
repository list remembers your **Open** or **All** filter.

- Press `a` to switch filters. Use `[o` and `]o` to step through visible comments.
- Press `Enter` to open the source, `f` to resolve or reopen, or `d` to delete after confirmation.
- Press `e` to edit, **Ctrl-G** to cycle priority or **Ctrl-T** to cycle status,
  then **Ctrl-S** to save. **Ctrl-C** discards the draft.
- On a thread with a reply, press `A` for its run, `T` for the transcript or
  `H` to request changes on an open thread.

Press `?` for shortcuts and **Tab** for all commands. Run `:ReviewToggleSigns`
to show or hide comment signs in source buffers.

[See the comment browser and all thread actions](doc/guide.md#in-the-comment-browser)

![Comment editor with a code excerpt, Bug intent, high priority and a requested change](doc/screenshots/editor.png)

## Hand comments to an agent

Install and sign in to the Codex, Cursor, or Claude CLI you want to use.
**Agents edit the current checkout.** Codex runs with workspace writes and no
approval prompts, Cursor uses `--force --trust`, and Claude uses `acceptEdits`.

1. In the diff, press `H` or click **H Assign** for the full checklist.
   To follow up on one open reply, press `K` on its line, then `H` in the thread.
2. Press `a` to toggle eligible comments. Use **Space** to select other open
   comments individually. Reopen closed comments before assigning them.
3. Press `i` to add instructions and **Tab** to inspect the prompt. Check the
   checkout and agent permissions. Press `?` for help in either pane.
4. Press `y` to copy the prompt or **Ctrl-R** to run it. With one configured
   agent, **Ctrl-R** starts it directly. With several, choose one from the picker.
   An overlapping active run requires confirmation.

[How selection and follow-ups work](doc/guide.md#assign-comments-or-request-another-pass)

![Handoff checklist with one comment selected, Codex access and a prompt preview with reviewer instructions](doc/screenshots/handoff.png)

## Monitor agent runs

Press `A` or click **A Runs** anywhere in the diff to list runs. From another
buffer in the checkout, run `:ReviewAgents`. To open the run linked to a reply,
press `K` on its line, then `A` in the thread. Press `q` to return to the thread.

The list shows active runs first, then runs with replies **ready for review**,
then history. Press `Enter` to open live output or a report. In a report,
press `Enter` on an entry to jump to its comment. Use `c` anywhere in the
run view to choose from all comments in that run.

In live output, move up to pause following and press `G` to catch up.
Press `H` in the output to expand or collapse the original handoff.

Press `R` to refresh or `?` for shortcuts. To stop a running agent, press `s`
and confirm. Closing Neovim leaves agents running. For a failed, stopped or
interrupted run, press `gR` to review the retry checklist before launching.

<details>
<summary>See the completed run report and transcript shortcuts</summary>

![Example report with one addressed comment, a reported check and a request for clarification](doc/screenshots/report.png)

Press `t` to switch between the report and transcript, or `r` for raw output.

</details>

## Verify a fix

In the diff, click **ready** or press `gr` to jump to a reply ready for review.
One match opens directly. With several, choose from the list. Use
`]r` and `[r` to cycle through them, including comments that share a line.

1. Press `Enter` on a report entry to jump to its comment. The card shows the
   latest reply. Press `T` for the transcript or `K` for earlier attempts.
2. From a run, press `S` for changes since last review or `D` for
   the full working tree diff. Both use the working tree, even from a branch review.
   Reported files guide navigation. The diff includes tracked edits from anyone.
   Verify the agent’s reported checks.
3. In the diff, press `f` to resolve the comment. For another pass, press `K`,
   then `H` to select the thread, then `i` to explain what remains.
   **Ready for review** leaves the decision to you.

When an agent reports a primary fix, LocoReview saves its code excerpt with
that attempt in `review.md`. The card follows the fix and keeps your original
comment and excerpt. Use `D` on the card to visit the fix in the checkout,
or `gl` to choose among multiple saved locations. Locations outside tracked hunks
open in source. Press `gA` to compare the latest saved primary excerpt with
the original or an earlier attempt. In a [read-only preview](doc/guide.md#read-saved-code),
press `?` for help or `q` to return.

Reports may include up to 12 `locations` per result, each with a repo-relative
`file`, inclusive `start_line` and `end_line` (1-based, up to 200 lines), and
a `role` of `primary`, `related`, or `test`. LocoReview checks the paths and
ranges against the checkout. If an agent lists a changed file without a
primary location, an exact replacement of the reviewed range can appear as
**Inferred**. This fallback is disabled for overlapping agent runs. Always
review the code, since other edits can occur during a run.

**Original code changed** means the agent reported a fix and LocoReview can
no longer locate the original lines or a primary replacement. You can resolve the comment without
reattaching it. To move it to a replacement line, press `r` on that line.

![Updated diff with the selected comment’s reply and checks expanded and the second comment collapsed in compact mode](doc/screenshots/reply.png)

## Storage and configuration

Set `ignore_whitespace = true` in `setup()` to hide whitespace-only changes in both diff views.

`review.md` includes code excerpts, comments, handoff instructions, and replies.
Choose whether to commit or ignore it. Run logs and cursor positions stay in
Neovim’s local state directory.

See the [user guide](doc/guide.md) for shortcuts by view, custom agents,
configuration and troubleshooting. The [preset commands](lua/locoreview/config.lua)
show the exact CLI arguments.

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
