# Using LocoReview in Neovim

Review a Git diff, leave comments on code and pick up where you left off. You can do a complete review without configuring an agent.

[Install](../README.md#install) · [First review](#your-first-review) · [Files and hunks](#move-through-a-diff) · [Comments](#work-with-comments) · [Agents](#work-with-an-agent) · [Settings](#configure-locoreview) · [Troubleshooting](#troubleshooting)

## Your first review

Start Neovim inside your Git repository. For this walkthrough, use a tracked file with a saved change.

1. Run `:ReviewPR`. Press `F`, move to the file you changed with `j` or `k` and press **Enter**.
2. Press `]c` to reach a hunk. Move to a changed line and press `c`.
3. Write a comment. Press **Tab** to switch its type and **Ctrl-S** to save.
4. Press `F`, **Tab**, then **Enter** to jump back to that comment in the diff.
5. Press `m` to mark the file reviewed. Use `]u` to find the next file needing review or `q` to close the diff.

Your comment stays open after you mark the file reviewed. Use `:ReviewList` to find it again. When the issue is fixed, press `f` on the comment to resolve it.

![A diff with two comments attached to lines of code](screenshots/diff.png)

Keys are case-sensitive. Type `gr` as `g` then `r`. In pairs such as `[f` and `]f`, the first moves backward and the second moves forward. Use Normal mode unless a section says otherwise. Press `?` in the main review for help and **Tab** for all commands. Scroll with `j` and `k`. Close help with `?`, **Esc** or `q`.

## Choose what to review

| I want to see… | Run |
| --- | --- |
| Staged and unstaged changes against HEAD | `:ReviewPR` |
| My branch's commits since it diverged from `origin/main` | `:ReviewPR origin/main` |
| Working tree changes since I marked each file | `:ReviewSinceLast` |
| Committed branch changes since I marked each file | `:ReviewSinceLast origin/main` |

Replace `origin/main` with your base branch. A branch comparison ends at `HEAD`. Plain `:ReviewPR` includes staged and unstaged edits and non-ignored untracked files, excluding the untracked review file and its lock. New files appear as **Untracked** until staged. A staged deletion takes precedence over a leftover copy at the same path.

The diff, **Comments** tab and **Handoff** checklist hide comments created before the comparison’s starting commit. For `:ReviewPR` that’s `HEAD`. For a branch comparison it’s the merge base. Comments made at the starting commit stay visible, including comments on uncommitted edits. After committing, use `:ReviewPR HEAD~1` to include comments from the previous commit.

To browse the full history, run `:ReviewList` from a source file. Press **Enter** to reveal an older thread in the diff. This leaves the **Comments** tab and **Handoff** checklist unchanged. Opening `:ReviewPR` again restores the normal filter. Comments without a saved commit stay visible.

## Move through a diff

![Diff help showing navigation pairs and the Tab shortcut for all commands](screenshots/help.png)

Bracket jumps wrap in both directions. Jumping to a hunk or comment opens its fold and keeps the file’s review mark.

| Key | What happens |
| --- | --- |
| `F` | Open the [review overview](#review-overview) to browse files and comments. |
| `[f` / `]f` | Jump to the previous or next file header. From inside a patch, `[f` first lands on that file's header. |
| `[u` / `]u` | Skip reviewed files and visit the previous or next **Unreviewed** or **Changed since review** file. |
| `[c` / `]c` | Jump between hunks, even after expanding the lines between them. |
| `[x` / `]x` | Reveal up to 10 unchanged lines above or below the current hunk or source excerpt. Repeat or use a count such as `5[x`. Inline hints show where to expand. |
| `[o` / `]o` | Visit each open thread, including several on the same line. The selected card moves closest to the code. |
| `[r` / `]r` | Step through comments with agent replies ready for review, including replies on the same line. |
| `gr` | Pick a reply ready for review and jump to its comment. A single match opens directly. |
| `go` | Open a current line in a new source tab. On a hunk header, jump to the first surviving line at or after the change, or the preceding line if needed. Removed lines from a private snapshot open in a read-only preview. Ordinary deleted lines have no working tree target. |
| `W` | Cycle from hiding trailing whitespace to showing every change, then ignoring all whitespace, then back. |
| `q` | Close the review. Reopen the same comparison to resume. |

The diff refreshes after you save a file, return to the review tab, refocus Neovim or finish an agent run. If a change makes an action unsafe, the review updates and asks you to try again.

**Read the gutters from left to right.** Each hunk header shows the inclusive line ranges before and after the change, including the visible context. A dash means that side has no lines. Red `-` rows have only a Before number, green `+` rows have only an After number, and unchanged rows have both. Stronger highlights pick out individual edits within a line.

**Whitespace** defaults to **Trim** (ignore trailing whitespace changes). Use `W` or click the whitespace setting to see **Exact** (every change) or **Ignore** (Git’s `-w`). Ignore can hide changes to indentation or spaces in strings. The filter applies to both review views and file progress. Snapshots retain the original text.

In **Exact**, two lines can look identical when only the line endings changed. Look for `LF → CRLF` (Unix to Windows line endings) or `CRLF → LF` in the hunk header.

### Review overview

The top bar shows your comparison, current file and its line changes on the left. The right side shows open comments, high-priority issues, shortcuts and review progress as space allows. In narrow splits, the bar shortens long paths from the left.

Press `F` or click the progress meter to open **Files**. **Tab** switches between **Files** and **Comments**. Each tab keeps its own search and cursor position until you close the window.

Long paths shorten in the middle in both lists. Highlight a shortened path to see it in full.

The file list starts on **All**, with the current file selected when available. In **Since last review**, the list and line counts reflect the smaller diff. Click the open or high-priority count to open [Comments](#in-the-comment-browser), including threads outside the listed files.

Files with open comments and no patch appear after the changed files with an **Unchanged** label. Nearby comments share an excerpt with three lines of context on either side. Use `[o` and `]o` to visit them or `go` to open the source. These files appear in **All** and **Open comments**. They stay out of **Needs review** and the progress meter, and you can’t mark them reviewed.

![Review overview with remaining files, open comment counts and review filters](screenshots/files.png)

- `f` cycles between **All**, **Needs review** and **Open comments**. A reviewed file can still have open comments.
- `/` filters by a case-insensitive substring of the full path. Submit an empty path to clear the filter. Path and status filters work together. The totals at the top still describe the whole comparison.
- Use `j` and `k` to move and **Enter** to jump. Press `q` or **Esc** to return without moving.

### Track your progress

Press `m` in the diff or Files to toggle a file’s review mark. The mark survives commits on the same branch and leaves comments open. In the full diff, the patch folds by default. Press `m` on the reviewed header to undo the mark.

A green **✓ Reviewed** marks a reviewed file. **↻ Changed since review** means there are new edits since you marked it. File headers keep change totals and outstanding comment counts visible when folded.

![Reviewed files with a green check and open comment counts](screenshots/marked.png)

Press `S` to switch between the full diff and changes since your last review. Each view remembers your place.

| File status | What you see after switching to changes since review |
| --- | --- |
| Unreviewed | The entire patch. This is what you see on your first pass. |
| Reviewed | The file is hidden until it changes again. |
| Changed since review | Only the edits since you marked it, including reversals that disappeared from the full diff. |

For example, if you reviewed a timeout change from `1000` to `5000` and it later becomes `3000`, the full diff shows `1000 → 3000`. Changes since review shows `5000 → 3000`.

![A one-line fix in Since last review, with compact cards for two open comments](screenshots/since.png)

In **Since last review**, pressing `m` hides the file you just marked. All remaining files need review.

To undo a mark, press `S` for the full diff, `F` to find the file, `m` on its header and `S` to return. If the file has left the full diff, its mark stays saved and there is no individual header to unmark.

**All files reviewed** means your marks match. If you ignore whitespace, **No changes since last review** can also mean that only whitespace changed.

**Starting over** — Run `:ReviewReset` from the diff to clear **all** marks and saved snapshots for this checkout, review file, branch and comparison. Confirm only if you want to reset the whole comparison. Comments are preserved.

## Work with comments

### From the diff

Comments start as single lines. Pause on a commented line to expand its focused card. Use `[o` and `]o` to move between threads, including comments on the same line.

Resolving a thread replaces its card with a green check and a count. Pause on the line to preview it. Press **Enter** to read the discussion or `f` to reopen it.

![A resolved thread collapsed to a green check and count beside the code](screenshots/resolved.png)

| Key | What happens |
| --- | --- |
| `c` | Add a comment at the cursor. On a private snapshot, choose a nearby current line instead. |
| **Enter** | Expand or collapse earlier replies on the selected comment. |
| `F` then **Tab** | Browse comments across the repository. The browser remembers its Open or All filter. |
| `e` | Edit a comment. |
| `f` | Resolve an open comment or reopen a closed one. |
| `d` | Delete a comment and its replies after confirmation. |
| `r` | Reply inline to the focused open thread. **Ctrl-S** saves and **Ctrl-C** cancels. |

If several comments share a line, `e`, `f` and `d` let you choose which to change. The picker marks the focused card with `›`. Deletion asks you to confirm the ID and location and defaults to **no**. To keep the discussion history, resolve the comment with `f`.

**Replying from the diff** — Use `[o` or `]o` to focus a thread when several share a line. Press `r` and type your reply. Saving adds it to the thread and queues it for the next handoff. You can keep reviewing before you send anything. Use `c` to raise a separate issue on the same line. Press **Enter** to read earlier replies.

### From a source file

Use your configured Neovim leader key for `<leader>`. With the default Neovim leader, `<leader>ra` means backslash, then `r`, then `a`.

| Default | Command | What happens |
| --- | --- | --- |
| `<leader>ra` | `:ReviewAdd` | Comment on the current line. In Visual mode, select several lines and use the same keys to comment on the range. |
| `<leader>rv` | `:ReviewShow` | Jump to a comment on this line in the review. Choose one if several overlap. |
| `<leader>rl` | `:ReviewList` | Browse repository comments. |
| `<leader>rP` | `:ReviewPR` | Open the working tree diff. |
| — | `:ReviewToggleSigns` | Show or hide source signs and report the new setting. |

### In the comment editor

Write the problem and any proposed fix in one multiline comment. The editor starts in Insert mode and shows up to three lines of the original code. New comments start **Open**.

![New comment on an options lookup, labeled Bug with high priority](screenshots/add.png)

| Key | What happens |
| --- | --- |
| **Tab** | Switch from Comment to Bug, Question, Suggestion, Nit and back to Comment. |
| `p` in Normal mode or **Ctrl-P** in Insert mode | Cycle priority through Low, Medium and High. |
| **@** in Insert mode | Find a [comment template](#comment-templates) by name. |
| **/** in Insert mode | Insert a [diagnostic](#diagnostics) from the selected line or range in a new comment. |
| **Ctrl-S** | Save the comment and close the editor. |
| **Ctrl-C** or `q` in Normal mode | Discard the draft. |
| **Esc** in Insert mode | Return to Normal mode and keep the draft open. |

Switch back to **Comment** to clear the type label. Editing leaves the thread’s status unchanged. Press `f` in the diff to resolve or reopen it.

![Editing a comment with its type and priority](screenshots/editor.png)

If a save fails, the draft stays open. If someone else edited the same comment, keep a copy of your draft and check the latest version before applying your changes.

### In the comment browser

In the diff, press `F` then **Tab** or run `:ReviewList` to open **Comments**. Press `f` to switch between **Open** and **All**. The browser remembers your choice. From a source file, `:ReviewList` opens only **Comments**, with **Tab** to change the filter.

Use `j` and `k` to move, `/` to search and `q` or **Esc** to close. Submit an empty search to clear it.

![Comments showing priority, file, line and a short preview](screenshots/comments.png)

The selected row shows its ID, full location, description and any suggested change. Press **Enter** to jump to the selected comment in the review. Edit, reply or resolve there. To send open comments to Neovim’s quickfix list, run `:ReviewQuickfix`.

## Work with an agent

Agents are optional. Install and sign in to the CLI you plan to use. **Running an agent can change files in your current checkout.** The included Codex command allows workspace writes without approval prompts, Cursor uses `--force --trust`, and Claude uses `acceptEdits`. Check the [configured commands](../lua/locoreview/config.lua) and review the prompt before starting a run.

### Assign comments or request another pass

Press `H` or click **H Handoff** in the diff to open the checklist. The top pane shows the checkout and selection. The bottom pane follows the highlighted comment, including unchecked comments. Press **Tab** to read the full prompt for the checked comments. Opening the handoff never starts a run. The highlighted border marks the active pane. Each file header counts selected comments against the total for that file. The checklist uses `[x]` for selected comments and `[ ]` for unselected comments.

![Agent handoff with RV-0001 selected and the reviewer’s test request in the prompt preview](screenshots/handoff.png)

**What appears in handoff?** The checklist groups outstanding work in the current comparison by file. Files with higher-priority requests come first. Within each file, requests appear in priority order, with ties in diff order. New requests, reviewer replies, edits to the request, reopened threads and failed attempts start checked, including those outside visible hunks. Closed threads, active assignments and replies awaiting your review stay out of the checklist. To hand off an older thread, open `:ReviewPR` with an earlier base.

**For another pass**, press `r` on the thread and save your feedback with **Ctrl-S**. Later, press `H` in the diff. The prompt snapshots each selected request, its thread identity, feedback and latest agent attempt. Changing the intent, severity, location, issue or requested change puts the thread back in the queue. Agents can look up earlier decisions in the review file and local run records, even in a fresh session.

| Key | Pane | What happens |
| --- | --- | --- |
| `j` / `k` | Checklist | Move to the next or previous comment, skipping headings. |
| `Space` | Checklist | Toggle the highlighted request. |
| `a` | Checklist | **Select 3** checks the three remaining eligible comments. **Clear 3** unchecks three eligible comments. The number updates as you work. |
| `j` / `k` | Preview | Scroll through the wrapped prompt. |
| `Tab` | Either | Expand the full prompt at the highlighted request if checked, or return to the checklist. |
| `i` | Either | Edit shared instructions for the entire run. Cancelling the input keeps your previous instructions. |
| `n` | Either | Start a new conversation on the next launch. Press again to use the previous session. |
| `y` | Either | Copy the prompt and close the handoff. If copying fails, the selection stays open. |
| **Ctrl-R** | Either | Open the agent picker when a preset is configured. |
| `s` | Either | Open the picker on **Sessions**. |
| `q` / `Esc` / **Ctrl-C** | Either | Cancel the handoff. |

**Before you run**, check the selection, working directory, prompt, [model](#default-models) and access. Even with a single preset, **Ctrl-R** opens the picker above the live prompt. Use `j` and `k` to highlight a choice. **Tab** keeps it and cycles through **Agents**, **Models** and **Sessions**. Press `s` to jump to **Sessions** for the highlighted agent.

- **Agents** shows permissions and the chosen model and conversation. Press **Enter** to open **Models**. Check the highlighted access warning below the preview on any picker tab.
- **Models** changes the model for this handoff. Choose **CLI default** to omit the model flag, or **Enter model name…** to type one.
- **Sessions** groups local runs by provider conversation. Choose **New conversation** or a previous conversation, including one from another Neovim instance. The picker shows the first request, branch, model, run count and last run time when available. A warning shows when the last run used a different branch. The prompt updates with the selected continuation instructions.

**Enter** on a model or session returns to **Agents**. **Ctrl-R** inside the picker launches the highlighted choices. Press `q` or **Esc** to return to the checklist without launching.

Custom commands control their own model and session options. With only custom commands configured, **Ctrl-R** runs the sole command or opens a chooser for several. With none configured, enter a command that reads the prompt from standard input.

**Continuing a conversation.** Each preset remembers its latest run in this checkout while Neovim stays open. **Codex ↩ #12** means your next handoff continues the conversation from run 12, even for different comments or after closing and reopening the diff. Check the indicator before switching tasks or branches in the same checkout. Each handoff still has its own number, prompt, transcript and report.

If the session is **busy**, wait or press `n` to start a separate conversation. Once launched, that new conversation becomes the one future handoffs follow. Cancelling leaves the previous conversation in place. A new Neovim instance starts fresh by default. To continue older work, select it explicitly in **Sessions**. After a failed, stopped or interrupted run, the next handoff defaults to a fresh conversation. A failed resume is recorded as a failure and never silently retried.

If a selected thread already has an active run, the confirmation names the run and defaults to **no**. If someone changes the request before launch, LocoReview refreshes the checklist. Check the selection and try again.

**Copying a prompt** requires a Neovim clipboard provider. Use `y` in the handoff.

### Monitor a run

Press `A` in the diff or run `:ReviewAgents`. The list shows active runs, replies ready for review and history. It updates automatically. Closing Neovim leaves agents running.

![Agent runs grouped by activity and review status](screenshots/runs.png)

Press **Enter** for live output. Move up to pause scrolling and press `G` to catch up. Press `H` to expand or collapse the original handoff. To stop a supported run, press `s` and confirm.

![Live output from a search test](screenshots/live.png)

On a finished run, **Enter** opens the report. Press **Enter** on a result to jump to that comment in the review. Use `t` to switch between the report and transcript. Press `q` or **Esc** to go back. If a run fails, its outstanding comments are available in the next handoff. If a reply cannot be saved, the run report keeps the result. The review and runs views retry saving it automatically without running the agent again. Newer feedback stays queued.

![A completed report with the reported location and check](screenshots/report.png)

### Verify a fix

**Ready for review** means the latest reply on an open comment comes from the assigned agent, the run finished and no run is active for that thread.

1. In the review, press `gr` or click the ready count. Choose a comment to see the latest reply. Press **Enter** for earlier attempts.
2. Verify the code and reported checks. Press `S` in the review to compare each file with the version you marked. This comparison includes all changes across sessions, including manual edits.
3. Press `f` to resolve the issue or `r` to explain what remains. Save with **Ctrl-S**. Press `H` when ready to send feedback.

![Sample reply showing the original code, saved primary location and reported check](screenshots/reply.png)

When a finished reply reports **Addressed** or **Already fixed**, the card follows the saved primary location if LocoReview can still find it. A later answer without a code change keeps that location. The original comment and excerpt stay in the thread.

Open comments reveal hidden context around their location. When code moves into another file, LocoReview can follow a unique copy of the saved block with its surrounding lines intact. When a single edit replaces the reviewed lines, the thread can cover the entire replacement. **Outdated** means the original or replacement code can no longer be identified reliably. You can still read earlier replies with **Enter**, reply with `r` or resolve with `f`.

### Read saved code

Press `go` on a removed snapshot line in **Since last review**. The read-only preview shows the file as it was when you marked it reviewed. Press `q` or **Esc** to return. When `go` opens a real source file, your usual Neovim keys apply.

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
| `diagnostic_fixes` | `{}` | Append a [suggested fix](#diagnostics) for a diagnostic's source and code. |
| `default_severity` / `default_author` | `"medium"` / unset | Set the priority and author for new comments. |
| `keymaps` | `true` | Set to `false` to turn off global shortcuts, or override `add`, `add_range`, `show`, `list` and `pr`. Commands and local view shortcuts still work. |
| `signs` | `{ enabled = true, priority = 20 }` | Control comment markers in source files. |
| `diff_only` / `base_branch` | `false` / automatic | Restrict source-file comments to lines changed in the committed branch diff against the chosen base. This setting does not choose the base for `:ReviewPR`. |
| `agents` | Codex, Cursor, Claude | Replace the preset list with your own commands. |
| `agent_log_limit_mb` | `256` | Maximum combined size in MiB of completed raw logs and transcripts per checkout. |
| `agent_models` | `{}` | [Set the default model](#default-models) for any built-in agent. |

### Comment templates

Type `@` at the start of a line or after whitespace. Type part of a name to narrow the list. For example, `@test` finds **Missing test** and **Brittle test**. Use **↑** and **↓** to move. **Enter** replaces the query with the template text. **Esc** hides the menu and keeps what you typed.

A template keeps your priority and fills in the type only when the comment is unlabeled. Edit the draft before saving with **Ctrl-S**.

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
    issue = "What happens when an existing caller omits this argument? Add a test for that case.",
  },
},
```

Set `builtin_comment_templates = false` to use only your own templates. With no custom entries, this disables **@**. If you previously used `comment_templates = {}` to disable templates, switch to `builtin_comment_templates = false`.

### Diagnostics

Open a new comment with `<leader>ra` on a line or Visual selection. Type `/` at the start of a line or after whitespace, then press **Enter** on `/diagnostic`. You can also type `/dia` and press **Enter**. If several diagnostics overlap the selection, choose one with **↑** or **↓** and press **Enter** again. **Esc** hides the menu and keeps what you typed.

The editor uses the diagnostics Neovim has when you open the draft. In a diff, `c` offers the same menu for current lines that match a loaded source buffer. Without a matching diagnostic, `/` stays literal.

The diagnostic replaces only the slash query. To include a suggested fix as a second paragraph, add `diagnostic_fixes` to your setup options. Match the exact source and code reported by Neovim, including capitalization.

```lua
diagnostic_fixes = {
  ["Ruff:ANN001"] = "Add an explicit type annotation for this argument.",
  ["eslint:no-unused-vars"] = "Remove the unused variable.",
},
```

For example, the Ruff preset produces this editable draft.

> Ruff [ANN001] Missing type annotation for function argument `request`
>
> Add an explicit type annotation for this argument.

Edit the text and press **Ctrl-S** to save the review comment. The source code stays unchanged.

### Default models

Add `agent_models` to your plugin's `opts` or the table passed to `setup`. Include only the agents you want to override. Use a model name your CLI accepts.

```lua
agent_models = {
  codex = "gpt-5.4",
  claude = "sonnet",
  cursor = "auto",
},
```

LocoReview passes each override as `--model` on both new and resumed runs. The picker starts with this setting. A selection in **Models** changes only the current launch and preserves preset permissions. Choices include configured and previously used models, local Codex cache entries and Claude aliases. Model availability depends on your CLI and account.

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

The review file contains comments, code excerpts, handoff instructions and agent replies. Inspect it before deciding whether to commit it or add it to `.gitignore`. Saved file snapshots, cursor positions and logs live under `stdpath("state")/locoreview/`. Run `:echo stdpath("state")` to find the state directory. Someone with a copy of the review file can read the discussion but may lack the local transcript.

After each run, the worker automatically removes the oldest completed runs’ raw logs and transcripts until they fit the configured limit. A single completed run larger than the limit can lose its logs too. Active output, prompts, reports, session references and review files are preserved. The limit applies to LocoReview logs only. It leaves the provider’s own storage untouched.

## Troubleshooting

| What you see | What to try |
| --- | --- |
| No changes in the diff | Press `W` to check for hidden whitespace changes. Save the file and check `git status`. Check whether Git ignores the file or the change is already committed. For committed work, supply a base branch. |
| A comment disappeared after resolution | Pause on the check mark or press `F` then **Tab** and use `f` to select **All**. |
| **Outdated** | Press **Enter** for earlier replies, `r` to reply or `f` to resolve. |
| A transcript is unavailable | Check the run history in the original checkout. Saved replies remain in the review. |
| Copy fails during handoff | Check Neovim's clipboard provider with `:checkhealth` or see `:help clipboard`. |
