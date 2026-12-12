# locoreview

Review Git diffs in Neovim, leave comments on code, and track fixes in `review.md`.
Work through comments yourself or send them to a local agent and review its replies inline.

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
2. Press `F` to pick a file. Move between hunks with `]c` and `[c`.
3. Press `c` on a line, describe the issue, and optionally suggest a change.
   **Ctrl-G** cycles priority, **Ctrl-S** saves, and **Ctrl-C** cancels.
4. Jump between open comments with `]o` and `[o`. Press `K` to read the thread,
   `e` to edit, or `f` to resolve or reopen. Press `C` to collapse other cards.

Press `R` to refresh, `?` for shortcuts, or `q` to close. Reopening the same diff
restores your position. If a comment needs reattachment, press `r` on its new line.

## Comment from a source file

| Default key | Command | Action |
| --- | --- | --- |
| `<leader>ra` | `:ReviewAdd` | Comment on the current line or visual selection |
| `<leader>rv` | `:ReviewShow` | Manage comments on this line |
| `<leader>rl` | `:ReviewList` | Browse repository comments |
| `<leader>rP` | `:ReviewPR` | Open the diff |

In the comment list, press `Enter` to visit the source, `a` to toggle open/all,
or `f` to resolve or reopen. Press `e` to edit a comment and **Ctrl-T** to cycle
its status before saving.

![Comment editor showing the line, priority, status, requested change, and save shortcuts](doc/screenshots/editor.png)

## Hand comments to an agent

Install and sign in to the Codex, Cursor, or Claude CLI you want to use.
**Agents edit the current checkout.** Codex runs with workspace writes and no
approval prompts, Cursor uses `--force --trust`, and Claude uses `acceptEdits`.

1. In the diff, press `H` to open the handoff. On a comment with a reply,
   `H` selects just that comment. Click **H Agent handoff** for the full checklist.
2. Use **Space** to toggle comments, `i` to add instructions, and **Tab** to
   inspect the prompt. Check the checkout and agent permissions.
3. Press **Ctrl-S** to copy the prompt or **Ctrl-R** to run it. With multiple
   agents, choose one from the picker. A single configured agent starts immediately.

![Handoff checklist with both comments selected and a live prompt preview for a demo command](doc/screenshots/handoff.png)

Press `A` in the diff and `Enter` on a run to see live output or its final report.
Press `s` and confirm to stop a run, or `R` to retry a failed, stopped, or
interrupted run. Closing Neovim leaves agents running.

<details>
<summary>See the completed run report and transcript shortcuts</summary>

![Demo run report with both outcomes, changed files, checks, and shortcuts for the transcript and checkout diff](doc/screenshots/report.png)

Press `t` to switch between the report and transcript, or `r` for raw output.

</details>

## Verify a fix

1. Press `c` on a report entry to jump to its comment. The card shows the
   latest reply. Press `T` for the transcript or `K` for earlier attempts.
2. Press `D` to inspect the reported file in the checkout diff. It includes
   your edits and changes from other runs. Verify the agent’s reported checks.
3. Press `f` to resolve the comment, or `H` then `i` to request another pass.
   **Ready for review** leaves the decision to you.

![Updated diff with the selected comment’s reply and checks expanded and the second comment collapsed in compact mode](doc/screenshots/reply.png)

## Storage and configuration

Set `ignore_whitespace = true` in `setup()` to hide whitespace-only changes in `:ReviewPR`.

`review.md` includes code excerpts, comments, handoff instructions, and replies.
Choose whether to commit or ignore it. Run logs and cursor positions stay in
Neovim’s local state directory.

See [the help file](doc/locoreview.txt) or `:help locoreview` for all shortcuts,
custom agents, and configuration. The [preset commands](lua/locoreview/config.lua)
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
