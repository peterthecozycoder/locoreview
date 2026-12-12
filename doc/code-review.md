# Locoreview code review

Reviewed on December 12, 2026 against `814cdf0`.

**Portfolio recommendation — ready to showcase.** The [README](../README.md) makes the workflow easy to understand without Lua experience. The strongest engineering evidence is in the tests for concurrent writes, comment relocation, and recovery from interrupted agent runs.

**Release recommendation — request changes.** Two reproducible cases can overwrite or discard review comments. Fix these before a release. The existing project layout and test strategy are sound enough to keep.

## Implementation update

Checklist items 1–4 are complete in the working tree. The recommendations and findings describe the original revision. On macOS, `make check` passed on Neovim 0.10.0 and 0.12.2 with **126 tests across 17 spec files** on each version. StyLua and Luacheck passed on all 48 Lua files.

- New comments receive a persistent thread ID. The comment and diff views check the selected comment against the current file under lock. A conflict keeps the draft open. Older comments receive an ID on their first successful edit.
- Unexpected top-level Markdown now blocks writes and reports the line and expected heading. Keep free-form notes inside a comment body.
- In `diff_only` mode, `ReviewAdd` now reports Git errors separately from unchanged lines. Tests use a temporary repository to exercise a missing base, a mixed range and a changed line.
- The startup test now checks `locoreview` and restores the module and load flag after each test. Adding an automatic setup call in a temporary copy made the test fail as expected.
- Removed the empty `doc/asdf` file.
- Added [development commands](../README.md#development) and a [CI workflow](../.github/workflows/test.yml) that checks formatting and linting once and tests Neovim 0.10.0 and stable with a pinned Plenary revision.

## Verification at review time

The local run passed **118 tests across 17 spec files**, with zero failures and zero errors. It used Neovim 0.12.2 on macOS and a locally installed copy of Plenary.

```sh
make test PLENARY_PATH="$HOME/.local/share/nvim/lazy/plenary.nvim"
```

For a fresh checkout, follow the [development instructions](../README.md#development). The original workflow targeted Ubuntu and Neovim 0.11.5. The initial review did not verify the advertised minimum of 0.10. The two reproductions below used temporary review files and called the storage functions directly.

## Findings

### 1. High priority — a delayed edit can overwrite a different comment

[ID allocation](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/store.lua#L55) uses the highest remaining number plus one. [Edit and delete callbacks](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/comment_view.lua#L127-L140) retain only the displayed ID when identifying the target.

1. Create comment A and retain its ID, `RV-0001`, as an open editor would.
2. Delete A and create comment B. B receives `RV-0001`.
3. Submit the pending edit for A using its original ID.

**Observed:** B received A's edited text. The file lock serialized the writes correctly, but the ID now referred to a different comment.

**Recommended fix:** Give each comment a persistent identity that survives edits and cannot be reused after deletion. Check it inside the locked transaction before applying a delayed action. Preserve the draft and explain the conflict if the target has changed. Account for older files that lack the identity.

**Regression test:** Extend [comment_view_spec.lua](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/tests/comment_view_spec.lua#L104) with both a pending edit and a pending delete confirmation. Replace the target while each action is pending. Verify the replacement remains untouched and the failed edit retains its draft.

### 2. High priority — a malformed heading can cause silent data loss

The [parser](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/parser.lua#L195-L217) skips unrecognized top-level lines. The [store](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/store.lua#L155-L172) rewrites the file using only the comments the parser returned.

1. Save one legacy comment outside a commit section.
2. Change its heading from `## RV-0001` to `### RV-0001`.
3. Load the file and add a new comment.

**Observed:** The load succeeded with zero comments. The next save removed the original comment.

**Recommended fix:** Reject comment headings that are invalid in the current section. Return the line number and expected heading format. Block writes when parsing fails. Decide explicitly how to preserve or reject other unrecognized top-level content.

**Regression test:** Add malformed legacy and grouped headings to [parser_spec.lua](../tests/parser_spec.lua). In [persistence_spec.lua](../tests/persistence_spec.lua), verify a failed add leaves the original file byte-for-byte unchanged.

### 3. Medium priority — Git failures look like unchanged lines

In [commands.lua](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/commands.lua#L60-L69), the `diff_only` check discards the error returned by [git.changed_lines](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/git.lua#L60). A missing base branch can produce the same warning as a valid diff with no matching changes.

Handle the Git error before checking ranges. Test an invalid base in a temporary repository and keep a separate case for a successful diff with unchanged lines.

### 4. Test correction — the startup test watches the wrong module

[plugin_spec.lua](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/tests/plugin_spec.lua#L5-L11) replaces `package.loaded["review"]`, while the public module is `locoreview`. The setup counter cannot reliably detect an accidental call to the actual module.

Replace and restore `package.loaded["locoreview"]`. Use teardown hooks to restore shared state even when an assertion fails. Verify the test catches an intentional setup call before reverting that temporary change.

## Project structure and file responsibilities

Keep the top-level layout. The [plugin entrypoint](../plugin/locoreview.lua) is small, [setup](../lua/locoreview/init.lua) is explicit, and implementation, tests, and user documentation are easy to locate. The 29 modules in [lua/locoreview](../lua/locoreview/) can stay in one directory until grouping them makes navigation easier.

| Area | Main files | Assessment |
| --- | --- | --- |
| Startup and configuration | `init.lua`, `config.lua`, `commands.lua`, `keymaps.lua` | Clear entry points with little startup logic. |
| Persistence | `store.lua`, `fs.lua`, `parser.lua`, `formatter.lua`, `types.lua` | Good separation of validation, serialization, and disk access. Preserve atomic replacement and locking. |
| Git and source tracking | `git.lua`, `git_diff.lua`, `anchor.lua` | Keep diff parsing and comment relocation separately testable. Consolidate repeated Git command handling. |
| Diff interface | `pr_view.lua`, `card.lua`, `progress.lua` | The main view owns too many independent behaviors. First candidate for extraction. |
| Agent execution | `runs.lua`, `run_worker.lua`, `replies.lua`, `transcript.lua` | Keep the worker boundary. Consider extracting run history management if it grows. |
| User interaction | `handoff.lua`, `run_view.lua`, `comment_view.lua`, `composer.lua`, `picker.lua` | The workflow-specific views are easy to find. Extract agent selection if the handoff view grows. |

### Where to split the largest file

At 711 lines, [pr_view.lua](../lua/locoreview/pr_view.lua) owns rendering, navigation, keyboard shortcuts, run synchronization, notifications, and window lifecycle. The clearest first step is to extract the code that builds display rows and maps them back to source locations from [refresh](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/pr_view.lua#L501).

Keep window ownership and public actions in `pr_view.lua`. Give the extracted renderer explicit inputs and test its returned rows and locations without opening a window. Then consider extracting navigation if it can operate on those locations independently. Keep the existing [view tests](../tests/pr_view_spec.lua) as protection during the refactor.

## Code quality

- **Consolidate repository discovery.** [fs.lua](../lua/locoreview/fs.lua) and [git.lua](../lua/locoreview/git.lua) both resolve the Git root. One returns nil outside a repository and the other falls back to the working directory. Make that fallback an explicit caller decision.
- **Keep Markdown escaping symmetric.** The parser and formatter repeat structural marker patterns. Share the rules or add paired round-trip cases for every marker.
- **Clarify status changes.** [store.transition](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/store.lua#L139) checks allowed transitions. [store.update](https://github.com/peterthecozycoder/locoreview/blob/814cdf01ca039b81f703913c0b88ee1ebbb35f8c/lua/locoreview/store.lua#L82) accepts any valid status submitted by the [editor](../lua/locoreview/composer.lua). Document and test whether direct changes between closed statuses are intentional.
- **Simplify compatibility code.** If standalone Lua is outside the support contract, remove shell fallbacks in `fs.lua` after verifying callers use Neovim.
- **Make shared data easier to read.** Add Lua language server annotations for comments, anchors, diffs, and agent runs. Rename local variables such as `next` to `updated_items` where they shadow Lua built-ins.
- **Keep naming changes selective.** Expanding `qf` to `quickfix` may help newcomers. Avoid renaming modules solely for style when the change would break callers.

## Tests and automation

The suite already exercises meaningful failures. [Persistence tests](../tests/persistence_spec.lua) cover failed file replacement, unsaved edits, and competing Neovim processes. [Anchor tests](../tests/content_anchor_spec.lua) exercise actual Git renames. [Run tests](../tests/runs_spec.lua) cover process interruption, retry, concurrent launches, and late replies.

After the four findings above, prioritize these gaps.

| Scenario | Expected behavior |
| --- | --- |
| Two editors change the same comment | A stale submission warns the reviewer and preserves their draft. |
| A process exits while holding a lock | The user gets a safe recovery path that protects an active writer. |
| Git produces a binary change, rename, deletion, or unusual path | Dedicated diff parser tests verify paths, status, and line numbers. |
| Setup runs twice with different options | Commands and mappings reflect the documented configuration behavior. |
| Minimum supported Neovim runs the suite | Installation guidance matches a tested version. |

At least six specs define a local `press()` helper with slightly different key handling. Share a helper that accepts the buffer and normalizes key codes. The 635-line `runs_spec.lua` could then be split by behavior into lifecycle, handoff, and report navigation tests.

Add StyLua for formatting and Luacheck for common mistakes. Configure them for Neovim globals. Expose `make format`, `make lint`, and `make check` alongside `make test`. Run the checks on the minimum supported Neovim release and a current stable release. Keep formatting-only changes separate from behavioral fixes.

## Portfolio presentation

Keep the screenshots, quick start, and explicit explanation of agent permissions. Add a short architecture guide linking the command entry point, comment store, and background worker. These give a reviewer three places to start reading without requiring familiarity with Neovim.

Remove the empty tracked file `doc/asdf`. The [UX review](ux-review.md) could become a useful design case study if it clearly distinguishes the original observations, shipped changes, and unresolved questions.

## Suggested implementation order

- [x] Add regression tests for stale comment identity and malformed headings, then fix both data-loss cases.
- [x] Surface Git errors and correct the startup test's module name.
- [x] Remove the empty documentation file.
- [x] Add formatting, linting, and minimum-version CI checks.
- [ ] Consolidate test helpers and cover the remaining failure scenarios.
- [ ] Clarify status rules and consolidate Git and Markdown helpers.
- [ ] Annotate shared data types and extract diff rendering.
- [ ] Add a short architecture guide and organize the UX history.
