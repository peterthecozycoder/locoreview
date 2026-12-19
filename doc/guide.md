# Using LocoReview in Neovim

Review a Git diff, leave comments on code and pick up where you left off. You can do a complete review without configuring an agent.

[Install](../README.md#install) · [First review](#your-first-review) · [Files and hunks](#move-through-a-diff) · [Comments](#work-with-comments) · [Agents](#work-with-an-agent) · [Settings](#configure-locoreview) · [Troubleshooting](#troubleshooting)

## Your first review

Start Neovim inside your Git repository. For this walkthrough, use a tracked file with a saved change.

1. Run `:ReviewPR`. Press `F`, move to the file you changed with `j` or `k` and press **Enter**.
2. Press `]c` to reach a hunk. Move to a changed line and press `c`.
3. Write a comment. Press **Tab** to add a suggested change if useful. Press **Ctrl-S** from either field to save.
4. Press `K` on that line to read the comment. Press `q` to return to the diff.
5. Press `M` to mark the file reviewed and move to the next file needing review. Press `q` to close the diff.

Your comment stays open after you mark the file reviewed. Use `:ReviewList` to find it again. When the issue is fixed, press `f` on the comment to resolve it.

![A diff with two comments attached to lines of code](screenshots/diff.png)

**Reading the shortcuts** — Keys are case-sensitive. Type `gr` as `g` then `r`. In pairs such as `[f` and `]f`, the first moves backward and the second moves forward. Use Normal mode unless a section says otherwise. Press `?` for help in the diff, comment browser, editor, handoff, run views and read-only previews. In the diff, comment browser and run views, press **Tab** while help is open to switch between essentials and more commands. Scroll with `j` and `k`. Close help with `?`, `Esc` or `q`.

## Choose what to review

| I want to see… | Run |
| --- | --- |
| Staged and unstaged changes against HEAD | `:ReviewPR` |
| My branch's commits since it diverged from `origin/main` | `:ReviewPR origin/main` |
| Working tree changes since I marked each file | `:ReviewSinceLast` |
| Committed branch changes since I marked each file | `:ReviewSinceLast origin/main` |

Replace `origin/main` with your base branch. Both comparisons exclude untracked files. Stage a new file to include it in the working tree diff. A branch comparison ends at HEAD, so use plain `:ReviewPR` to inspect uncommitted edits.

## Move through a diff

![Diff help showing navigation pairs and the Tab shortcut for all commands](screenshots/help.png)

Bracket jumps wrap in both directions. Jumping to a hunk or comment opens its fold and keeps the file’s review mark.

| Key | What happens |
| --- | --- |
| `F` | Open the [review overview](#review-overview) and jump to a file, including binary files. |
| `[f` / `]f` | Jump to the previous or next file header. From inside a patch, `[f` first lands on that file's header. |
| `[u` / `]u` | Skip reviewed files and visit the previous or next **Unreviewed** or **Changed since review** file. |
| `[c` / `]c` | Jump between hunks, even after expanding the lines between them. |
| `[x` / `]x` | Reveal up to 10 unchanged lines above or below the current hunk. Repeat or use a count such as `5[x`. Inline hints show where to expand. |
| `[o` / `]o` | Visit each open thread, including several on the same line. The selected card moves closest to the code. |
| `[r` / `]r` | Step through comments with agent replies ready for review, including replies on the same line. |
| `gr` | Pick a reply ready for review and jump to its comment. A single match opens directly. |
| `go` | Open a current line in a new source tab. On a hunk header, jump to the first surviving line at or after the change, or the preceding line if needed. Removed lines from a private snapshot open in a read-only preview. Ordinary deleted lines have no working tree target. |
| `W` | Cycle from hiding trailing whitespace to showing every change, then ignoring all whitespace, then back. |
| `C` | Toggle compact cards. Only the focused card expands in compact mode. |
| `R` | Refresh the diff after editing files. |
| `q` | Close the review. Reopen the same comparison to resume. |

**Read the gutters from left to right.** Each hunk header shows the inclusive line ranges before and after the change, including the visible context. A dash means that side has no lines. Red `-` rows have only a Before number, green `+` rows have only an After number, and unchanged rows have both. Stronger highlights pick out individual edits within a line.

**Whitespace** defaults to **Trim** (ignore trailing whitespace changes). Use `W` or click the whitespace setting to see **Exact** (every change) or **Ignore** (Git’s `-w`). Ignore can hide changes to indentation or spaces in strings. The filter applies to both review views and file progress. Snapshots retain the original text.

In **Exact**, two lines can look identical when only the line endings changed. Look for `LF → CRLF` (Unix to Windows line endings) or `CRLF → LF` in the hunk header.

### Review overview

The top bar shows your comparison, current file and its line changes on the left. The right side shows open comments, high-priority issues, shortcuts and review progress as space allows. In narrow splits, the bar shortens long paths from the left.

When there are changed files, press `F` or click the progress meter, open count or high-priority count. Each opens the overview on **All**, with the current file selected when available. It shows files left to review, additions and deletions in the current comparison, and open comments by priority. In **Since last review**, the file list and line counts reflect that smaller diff. The open count includes threads outside the listed files.

![Review overview with remaining files, open priorities and review filters](screenshots/files.png)

- **Tab** cycles between **All**, **Needs review** and **Open comments**. A reviewed file can still have open comments.
- `/` filters by a case-insensitive substring of the full path. Submit an empty path to clear the filter. Path and tab filters work together. The totals at the top still describe the whole comparison.
- Use `j` and `k` to move and **Enter** to jump. Press `q` or **Esc** to return without moving.

### Track your progress

Press `m` in the diff to mark a file reviewed. The mark survives commits on the same branch and leaves comments open. In the full diff, the patch folds by default. Press `m` on the reviewed header to undo the mark. Press `M` to mark and advance, or to advance past an already reviewed file.

A green **✓ Reviewed** marks a reviewed file. **↻ Changed since review** means there are new edits since you marked it. File headers keep change totals and outstanding comment counts visible when folded.

![Reviewed files with a green check and open comment counts](screenshots/marked.png)

Press `S` to switch between the full diff and changes since your last review. Each view remembers your place.

| File status | What you see after switching to changes since review |
| --- | --- |
| Unreviewed | The entire patch. This is what you see on your first pass. |
| Reviewed | The file is hidden until it changes again. |
| Changed since review | Only the edits since you marked it, including reversals that disappeared from the full diff. |

For example, if you reviewed a timeout change from `1000` to `5000` and it later becomes `3000`, refresh with `R`. The full diff shows `1000 → 3000`. Changes since review shows `5000 → 3000`.

![A one-line fix in Since last review, with compact cards for two open comments](screenshots/since.png)

In changes since review, both `m` and `M` remove the marked file from view and advance. All visible files need review, so the essentials page groups the mark keys and shows only the file header pair for file navigation. Both navigation pairs still work.

To undo a mark, press `S` for the full diff, `F` to find the file, `m` on its header and `S` to return. If the file has left the full diff, its mark stays saved and there is no individual header to unmark.

**All files reviewed** means your marks match. If you ignore whitespace, **No changes since last review** can also mean that only whitespace changed.

**Starting over** — Run `:ReviewReset` from the diff to clear **all** marks and saved snapshots for this checkout, review file, branch and comparison. Confirm only if you want to reset the whole comparison. Comments are preserved.

## Work with comments

### From the diff

Resolving a thread replaces its card and reply with a green check and a count. Move onto its line or into its range to reveal it. Move away to hide it again. Press `K` to read the discussion or `f` to reopen it.

![A resolved thread collapsed to a green check and count beside the code](screenshots/resolved.png)

| Key | What happens |
| --- | --- |
| `c` | Add a comment at the cursor. On a private snapshot, choose a nearby current line instead. |
| `K` | Open all threads on this line, focused on the selected card. Read earlier replies or use the thread actions below. |
| `L` | Browse comments across the repository. The browser remembers its Open or All filter. |
| `e` | Edit a comment. |
| `f` | Resolve an open comment or reopen a closed one. |
| `d` | Delete a comment and its replies after confirmation. |
| `r` | Reattach a displaced comment. Move to the **replacement line** first, then press `r` and choose the comment. |

If several comments share a line, `e`, `f` and `d` let you choose which to change. The picker marks the focused card with `›`. Deletion asks you to confirm the ID and location and defaults to **no**. To keep the discussion history, resolve the comment with `f`.

**Thread actions from the diff** — Press `K`, select a thread with a reply and press `H` to request changes on that open thread or `A` to inspect its linked run. These actions use the latest reply in the selected thread. Press `q` to go back one screen. These actions also work in `:ReviewShow` and `:ReviewList`.

### From a source file

Use your configured Neovim leader key for `<leader>`. With the default Neovim leader, `<leader>ra` means backslash, then `r`, then `a`.

| Default | Command | What happens |
| --- | --- | --- |
| `<leader>ra` | `:ReviewAdd` | Comment on the current line. In Visual mode, select several lines and use the same keys to comment on the range. |
| `<leader>rv` | `:ReviewShow` | Read every thread on this line, including resolved comments. |
| `<leader>rl` | `:ReviewList` | Browse repository comments. |
| `<leader>rP` | `:ReviewPR` | Open the working tree diff. |
| — | `:ReviewToggleSigns` | Show or hide source signs and report the new setting. |

### In the comment editor

The editor opens in Insert mode with the cursor in **Comment**. When available, the editor shows up to three lines of the original code excerpt. Press **Tab** to add a **Suggested change**. Both fields support multiline Markdown and have separate undo histories. New comments start **Open**.

Type describes the kind of feedback. Priority describes its urgency. For example, you can ask a high-priority question. Leave the type at **Comment** for an unlabeled note. The saved label appears on the diff card and in the comment browser.

![New comment on an options lookup, labeled Bug with high priority](screenshots/add.png)

| Key | Mode | What happens |
| --- | --- | --- |
| **Ctrl-S** | Insert or Normal | Save the comment and close the editor. |
| **Tab** / **Shift-Tab** | Insert or Normal | Switch between Comment and Suggested change. |
| `/` | Insert | Choose Question, Suggestion, Bug, Nit or Comment. |
| **@** | Insert | Find a [comment template](#comment-templates) by name at the cursor. |
| **Ctrl-P** | Insert or Normal | Insert a [comment template](#comment-templates). |
| **Ctrl-G** | Insert or Normal | Cycle priority through Low, Medium and High. |
| **Ctrl-T** | Insert or Normal, existing comments only | Cycle status through Open, Resolved, Blocked and Won’t fix. |
| **Ctrl-C** | Insert or Normal | Discard the draft, including any priority and status changes. |
| **Esc** | Insert | Return to Normal mode and keep the draft open. |
| `?` | Normal | Show the editor shortcuts on one page. Press `?` again to close help. |
| `q` | Normal | Discard the draft. |

Type `/` at the start of a line or after whitespace in either field. Filter the menu as you type, then use **↑** or **↓** and **Enter**. Try `/bu` for Bug or `/comment` to remove the label. Selecting a type removes the slash command from your text. **Esc** dismisses the menu and keeps the text. This works even with templates disabled.

While typing, `?` and `q` are ordinary text. To check a shortcut mid-sentence, press **Esc**, then `?`. Close help and press `i` to resume editing.

If **Comment** is empty, saving moves the cursor there and keeps your suggested change. If writing the review file fails, both fields and your selections stay open. Correct the problem and press **Ctrl-S** again. If another editor changed the same thread, copy any text you want to keep before cancelling, refreshing with `R` and reopening the comment.

### In the comment browser

The title shows where you are, which filter is active and how many comments are visible.

- **One line** opens with `K` in the diff or `:ReviewShow` in source. It starts on **All**, including resolved threads. Changing the filter here lasts until you close the browser.
- **Repository** opens with `L` in the diff or `:ReviewList` from any buffer in the checkout. It starts on **Open** and remembers your last filter.

![Repository browser showing two open threads with their priorities, types and suggested changes](screenshots/comments.png)

| Key | What happens |
| --- | --- |
| `[o` / `]o` | Move backward or forward through the visible threads. Navigation wraps at both ends. |
| `/` | Search the displayed text with Neovim search. |
| `a` | Switch between **Open** and **All**. Use **All** to find a resolved comment. |
| `Enter` | Visit the selected comment in source. If the line was removed, stay in the browser. |
| `e` | Edit the comment, suggested change, type, priority or status. |
| `f` | Resolve an open comment or reopen a closed one. Reopening clears the assignment and keeps the history. |
| `d` | Delete the selected comment and all its replies after confirmation. |
| `R` | Reload the review and keep the selected thread if it still exists. |
| `p` | Find a visible comment with your [configured picker](#configure-locoreview) and open its source. One match opens directly. Cancel to keep your place. |
| `Q` | Send the visible comments to Neovim’s quickfix list, sorted by priority. Threads without a source target open at their entry in the review file. |
| `O` | Open the review Markdown file. |
| `?` / `Tab` | Open help, then switch between essentials and all commands. |
| `q` / `Esc` | Close the browser or the help panel above it. |

Press `e` to edit the selected comment. **Ctrl-T** changes its status, `/` in Insert mode changes its type and **Ctrl-G** changes its priority. Press **Ctrl-S** to save or **Ctrl-C** to discard. If resolving or deleting removes a thread from the list, the browser selects the next visible thread, or the previous one if you were at the end.

![Editing RV-0001 with the status shortcut available alongside type and priority](screenshots/editor.png)

#### Review a reply

Each thread shows the original request followed by the newest reply and earlier attempts. Reply actions target the **Latest reply** even when your cursor is on an earlier attempt.

| Key | What happens |
| --- | --- |
| `H` | Request changes. The handoff starts with just this open thread selected and includes the latest reply. |
| `A` / `T` | Open the linked run or transcript. Press `q` to return to the thread. If local run history is missing, you can still read the saved reply. |
| `P` | Inspect the saved changes for the latest reply’s run. |
| `D` | Visit the reported fix in the working tree. This can switch away from a branch comparison. |
| `gl` | Choose among multiple saved locations. With one location, use `D`. |
| `gA` | Compare two saved excerpts. Press `q` to return to the browser. |

**Shortcut aliases** — `[c` and `]c` also navigate comments in the browser. In the diff they navigate hunks. Browser **Ctrl-G** and `S` now show reminders for editing priority and running `:ReviewToggleSigns`. Neither changes your data or settings.

## Work with an agent

Agents are optional. Install and sign in to the CLI you plan to use. **Running an agent can change files in your current checkout.** The included Codex command allows workspace writes without approval prompts, Cursor uses `--force --trust`, and Claude uses `acceptEdits`. Check the [configured commands](../lua/locoreview/config.lua) and review the prompt before starting a run.

### Assign comments or request another pass

Press `H` or click **H Handoff** in the diff to open the checklist. The top pane shows the checkout and selection. The bottom pane previews the prompt. Opening the handoff never starts a run. The highlighted border marks the active pane. Each file header counts selected comments against the total for that file. The checklist uses `[x]` for selected comments, `[ ]` for unselected comments and `[-]` for closed comments.

![Agent handoff with RV-0001 selected and the reviewer’s test request in the prompt preview](screenshots/handoff.png)

**Which comments start checked?** The general checklist selects open comments attached to the current diff that have no active run and no reply ready for review. A previous assignment alone doesn’t exclude a comment.

**For another pass**, open an unresolved thread with a reply and press `H`. From the diff, use `K` then `H`. Only that thread starts checked, and the prompt includes the latest reply. Press `i` to explain what remains.

| Key | Pane | What happens |
| --- | --- | --- |
| `j` / `k` | Checklist | Move to the next or previous comment, skipping headings. |
| `Space` | Checklist | Toggle one open comment, including one outside the diff, already running or ready for review. Reopen a closed comment with `f` in the browser first. |
| `a` | Checklist | **Select 3** checks the three remaining eligible comments. **Clear 3** unchecks three eligible comments. The number updates as you work. |
| `j` / `k` | Preview | Scroll through the wrapped prompt. |
| `Tab` | Either | Switch between the checklist and preview. |
| `i` | Either | Edit instructions. Cancelling the input keeps your previous instructions. |
| `n` | Either | Start a new conversation on the next launch. Press again to use the previous session. |
| `y` | Either | Copy the prompt and close the handoff. If copying fails, the selection stays open. |
| **Ctrl-R** | Either | Run with the displayed agent, choose an agent or enter a command. |
| `?` | Either | Show shortcuts and selection rules. Press `?` again to return to the same pane. |
| `q` / `Esc` / **Ctrl-C** | Either | Cancel the handoff. |

The **exception** count appears when you select comments outside the eligible group. For example, if two comments are eligible and you select a third that’s ready for review with **Space**, the title shows **3 of 3 selected · 1 exception**. Press `a` to leave only that third comment checked. Press `a` again to restore the other two.

**Before you run**, check the selection, working directory, prompt, [model](#default-models) and access. With one configured agent, the checklist shows those details and **Ctrl-R** starts it directly. With several, **Ctrl-R** opens the agent chooser with those details. With none, enter a command that reads the prompt from standard input. Custom commands have unknown access. Cancelling the chooser leaves the handoff open.

**Continuing a conversation.** Each preset remembers its latest run in this checkout while Neovim stays open. **Codex ↩ #12** means your next handoff continues the conversation from run 12, even for different comments or after closing and reopening the diff. Check the indicator before switching tasks or branches in the same checkout. Each handoff still has its own number, prompt, transcript and report.

If the session is **busy**, wait or press `n` to start a separate conversation. Once launched, that new conversation becomes the one future handoffs follow. Cancelling leaves the previous conversation in place. A new Neovim instance starts fresh. So does a handoff after a failed, stopped or interrupted run, or when the CLI returned no usable session ID. A failed resume is recorded as a failure and never silently retried.

If a selected thread already has an active run, the confirmation names the run and defaults to **no**. If someone changes the request or closes the thread before launch, return to the review, refresh with `R` and reopen the handoff.

**Copying a prompt** requires a Neovim clipboard provider. Use `y` in the handoff. **Ctrl-S** also copies in the handoff and saves a draft in the comment editor.

### Monitor a run

Run `:ReviewAgents`, press `A` in the diff or click **A Runs** to see all runs in this checkout. For the run linked to a reply, press `K` then `A` from the diff. The list shows active runs first, then runs with replies **ready for review**, then history. Closing Neovim leaves agents running.

![Example agent runs grouped by activity and review status](screenshots/runs.png)

Live output follows the last line. Move the cursor up to pause scrolling while the agent continues working. The title counts new lines while paused. Press `G` to catch up. The handoff starts folded so the output is visible immediately. Press `H` to read the prompt and again to collapse it.

![Live output following a command, a patch and a test run](screenshots/live.png)

| Key | What happens |
| --- | --- |
| `Enter` in the list | Open live output for an active run or the report for an ended run. |
| `Enter` on a report entry | Jump to that comment in the diff. When a newer attempt has replaced it, open the older run’s saved changes instead. |
| `c` | Choose a comment from the whole run, even in live output or a report without structured results. One available comment opens directly. |
| `H` in output | Expand or collapse the original handoff. |
| `G` in output | Jump to the end and resume following live output. |
| `t` | Switch between report and transcript after a run ends. |
| `r` | Open raw output from the report or switch between raw and formatted output. |
| `R` | Refresh the list, report or output in place. |
| `gR` | Prepare a retry for a failed, stopped or interrupted run. Review the previous instructions and remaining open threads in the handoff before launching. |
| `s` | Stop a running agent if supported. Confirm with **Yes**. The default is **No**. |
| `P` | Inspect changes saved for the selected run from the list, report or transcript. |
| `D` / `S` | Open the full working tree diff or working tree changes since last review. Both leave a branch comparison and use reported files to guide navigation. |
| `?` | Show shortcuts for this screen. Press `Tab` for all commands. |
| `q` / `Esc` | Return to the selected run in the list or, for a direct link, to the invoking thread or diff. Switching output modes adds no extra steps. |

**Changes during one run.** Select a finished run and press `P`. Jump between files with `[f` and `]f`, and between hunks with `[c` and `]c`. Press `q` to return. The saved patch stays the same after retries and later edits.

![Saved changes during a single run](screenshots/patch.png)

LocoReview compares the checkout just before launch and at completion. The patch includes whitespace changes and new non-ignored files, and excludes the review file. Your staged changes stay intact. Other edits made at the same time may appear too. **Overlapping runs** flags known concurrent agent activity. Use a separate checkout per agent if you need strict attribution. Earlier versions did not save patches.

**Upgrading** — Retry moved from `R` to `gR`. Use `Enter` for the comment under the cursor and `c` to choose across the run.

### Verify a fix

**Ready for review** means the latest reply on an open comment comes from the assigned agent, the run finished and no run is active for that thread. Open, assigned and ready counts overlap. Read the outcome and check the code before resolving anything.

1. In the diff, press `gr` or click the ready count. Choose a comment to see the latest reply. Press `K` for earlier attempts.
2. Use the keys below to inspect the work. Verify any reported checks. The working tree may also contain edits from other people or processes.
3. Press `f` to resolve the issue. For another pass from the diff, press `K`, then `H`, then `i` to explain what remains.

![Sample reply showing the original code, saved primary location and reported check](screenshots/reply.png)

| Diff key | What happens |
| --- | --- |
| `P` | Inspect the changes saved for the run linked to this reply. |
| `D` | Open the full working tree diff. On a reply, visit the primary fix or first saved location. Without locations, use the reported files or the comment file. |
| `gl` | Choose among multiple saved locations, including related changes and tests. With one location, use `D`. |
| `gA` | Compare the latest saved primary fix with the original or an earlier attempt. Press `q` to close the comparison. |
| `T` | Open the transcript for the latest reply. Press `q` to return directly to the diff. |

Both `D` and `gl` can switch you from a branch comparison to the working tree. Cancelling the picker keeps your comparison. A location outside tracked hunks opens in source and leaves your diff intact. If the location is stale, inspect the saved reply with `K`. Reopen the branch with `:ReviewPR origin/main` or your chosen base.

When a finished reply reports **Addressed** or **Already fixed**, the card follows the saved primary location if LocoReview can still find it. The original comment and excerpt stay in the thread. **Original code changed** means neither the original nor a primary replacement could be located. You can resolve the thread with `f` or move to a replacement line and press `r`.

### Read saved code

Saved code opens in a read-only tab. Press `?` for help. Press `q` or **Esc** to close help, then again to return to the same place in the diff or comment browser.

- **Compare attempts** with `gA` on a reply. Before identifies the original or earlier attempt. After identifies the latest saved primary fix. The gutters show absolute line numbers in the saved files. **Identical excerpts** means the saved text matches, even if the file or line numbers changed. With fewer than two excerpts, the current view stays open.
- **Inspect a removed line** with `go` in **Since last review**. The preview shows the file as it was when you marked it reviewed. The top bar identifies the revision, path and selected line. When `go` opens a real source file, your usual Neovim keys apply.

![Saved excerpts comparing the original options lookup to the reported fix](screenshots/compare.png)

## Configure LocoReview

With lazy.nvim, put the settings below in `opts`. With another plugin manager, pass the same table to `require("locoreview").setup()`.

```lua
{
  "peterthecozycoder/locoreview",
  opts = {
    collapse_reviewed = false,
    default_severity = "low",
    keymaps = { pr = "<leader>rd" },
  },
}
```

| Setting | Default | Use it to… |
| --- | --- | --- |
| `review_file` | `"review.md"` | Choose a path relative to the repository root or an absolute path. |
| `collapse_reviewed` | `true` | Set to `false` to keep reviewed patches expanded. |
| `ignore_whitespace` | `"trailing"` | Hide trailing whitespace changes. Set `false` for exact changes or `true` to ignore all whitespace. |
| `builtin_comment_templates` | `true` | Include the 11 [built-in templates](#comment-templates). |
| `comment_templates` | `{}` | Add your own [comment templates](#comment-templates) after the built-ins. |
| `default_severity` / `default_author` | `"medium"` / unset | Set the priority and author for new comments. |
| `keymaps` | `true` | Set to `false` to turn off global shortcuts, or override `add`, `add_range`, `show`, `list` and `pr`. Commands and local view shortcuts still work. |
| `signs` | `{ enabled = true, priority = 20 }` | Control comment markers in source files. |
| `picker` | `{ enabled = true, backend = "auto" }` | Configure `p`. Auto tries Telescope, fzf-lua, Snacks, then `vim.ui.select`. Force `telescope`, `fzf_lua` or `snacks`, or use `none` for `vim.ui.select`. Set `enabled = false` to disable `p`. |
| `diff_only` / `base_branch` | `false` / automatic | Restrict source-file comments to lines changed in the committed branch diff against the chosen base. This setting does not choose the base for `:ReviewPR`. |
| `agents` | Codex, Cursor, Claude | Replace the preset list with your own commands. |
| `agent_models` | `{}` | [Set the default model](#default-models) for any built-in agent. |

### Comment templates

In either field, type `@` at the start of a line or after whitespace. Type part of a name to narrow the list. For example, `@test` finds **Missing test** and **Brittle test**. Use **↑** and **↓** (or **Ctrl-P** and **Ctrl-N**) to move. **Enter** replaces the query with the template text and appends the corresponding text to the other field. **Esc** hides the menu and keeps what you typed. **Tab** still switches fields.

With the menu closed, **Ctrl-P** opens the full picker and appends the template to your draft. Both shortcuts keep your priority and fill in the type only when the comment is unlabeled. Edit the draft before saving with **Ctrl-S**.

| Type | Built-in templates |
| --- | --- |
| Question | Defensive programming, Unnecessary abstraction, Existing solution, Assumed requirement, Hidden error, Brittle test, Breaking change |
| Suggestion | Overengineering, Scope creep, Missing test, Readability |

Add `comment_templates` to your setup options. Your templates appear after the built-ins in the order you list them. To replace one built-in, give your template the same name.

Each custom entry needs a unique single-line `name` and an `issue`. Both `requested_change` and `intent` are optional. The `intent` field sets the comment type. Its values are `question`, `suggestion`, `bug` and `nit`.

```lua
comment_templates = {
  {
    name = "Existing callers",
    intent = "question",
    issue = "What happens when an existing caller omits this argument?",
    requested_change = "Add a test for the original call signature.",
  },
},
```

Set `builtin_comment_templates = false` to use only your own templates. With no custom entries, this disables both **@** and **Ctrl-P**. If you previously used `comment_templates = {}` to disable templates, switch to `builtin_comment_templates = false`.

### Default models

Add `agent_models` to your plugin's `opts` or the table passed to `setup`. Include only the agents you want to override. Use a model name your CLI accepts.

```lua
agent_models = {
  codex = "gpt-5.4",
  claude = "sonnet",
  cursor = "auto",
},
```

LocoReview passes each override as `--model` on both new and resumed runs. You keep the preset’s permissions and there is no additional picker. Omit a key to let the CLI choose.

The handoff shows the override, the model reported by a continuing session, or a recognizable local default, in that order. LocoReview checks simple top-level Codex settings (including reasoning effort), Claude settings and `ANTHROPIC_MODEL`, and Cursor CLI settings. **CLI default** means the model could not be determined ahead of time. Profiles, aliases and provider policies may affect the final choice. The run report distinguishes the model reported by the CLI from a configured default.

### Custom agents

Automatic resume and model overrides apply to the preset commands. LocoReview passes custom command arguments through unchanged, so include any model flags in the command itself.

Each command runs from the repository root and reads the prompt from standard input. Supply the executable and each argument as separate strings. For example, if you have a CLI called `my-review-agent` that accepts `--stdin`, add the following entry to `opts`.

```lua
agents = {
  { name = "Local agent", command = { "my-review-agent", "--stdin" } },
},
```

To type a command each time, set `agents = {}`. With multiple presets you can also select **Custom command…** in the chooser.

The prompt includes the [expected response format](../lua/locoreview/replies.lua). End the response with a fenced JSON block containing one result per assigned comment ID. A result can include up to 12 `locations`. Each needs a repository-relative `file`, inclusive 1-based `start_line` and `end_line` spanning at most 200 lines, and a `role` of `primary`, `related` or `test`.

LocoReview checks locations against the checkout and saves excerpts with the reply. If an **Addressed** result lists a changed file without a valid primary location, an exact replacement of the reviewed range can appear as **Inferred**. Overlapping runs disable this fallback.

### Where your review lives

The review file contains comments, code excerpts, handoff instructions and agent replies. Inspect it before deciding whether to commit it or add it to `.gitignore`. Saved file snapshots, cursor positions, run patches and logs live under `stdpath("state")/locoreview/`. Run `:echo stdpath("state")` to find the state directory. Someone with a copy of the review file can read the discussion but may lack the local transcript.

## Troubleshooting

| What you see | What to try |
| --- | --- |
| No changes in the diff | Press `W` to check for hidden whitespace changes. Save the file and check `git status`. Check whether the file is untracked or the change is already committed. For committed work, supply a base branch. |
| A comment disappeared after resolution | Move to the check mark on the line, press `K` there, or press `a` in the comment browser to show All. |
| **Needs reattachment** | In the diff, move to the replacement line and press `r`. |
| **Original code changed** | Read the reply with `K`. Resolve with `f` if satisfied, or reattach with `r` on the new line. |
| **Changes unavailable** | Snapshot capture failed or timed out. Read the report and transcript. Use `D` to see the current checkout, which can include unrelated edits. |
| A transcript is unavailable | Check the run history in the original checkout. Use `K` for saved replies. |
| Copy fails during handoff | Check Neovim's clipboard provider with `:checkhealth` or see `:help clipboard`. |
