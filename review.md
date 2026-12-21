# Review Comments

## Commit a96025ce34dee6e8f948ab2f2a919c87c6ae8ae0

### RV-0001
file: lua/locoreview/comment_view.lua
line: 93
end_line: 
anchor: {"before":["        cells = math.min(cells, math.floor(width * 0.36))","        for _, match in ipairs(matches) do","          local item = match.item"],"selected":["          row(item.thread or item.id, item)"],"after":["          local open = item.status == \"open\"","          local status = open and item.severity:upper() or ui.statuses[item.status]","          local color = open and \"LocoReview\" .. item.severity:gsub(\"^%l\", string.upper)"]}
severity: medium
status: open
author: 
thread: 5f5e55ac8bee6749f085b36797e12fd6
created_at: 2026-12-20T03:13:09Z
updated_at: 2026-12-20T03:13:09Z

issue:
test

---

### RV-0002
file: lua/locoreview/panel.lua
line: 27
end_line: 
anchor: {"before":["function M.preview_width(columns, margin)","  local target = math.max(100, math.floor(columns * 0.85))","  return math.max(1, math.min(target, columns - margin))"],"selected":["end"],"after":["","function M.clip(text, cells)","  if cells <= 0 then return \"\" end"]}
severity: medium
status: open
author: 
thread: 007cf2f19f0483b5882abf3d27a87277
created_at: 2026-12-20T03:13:16Z
updated_at: 2026-12-20T03:13:16Z

issue:
test2

---

## Commit 87df3fbb7d2c0e23373eeb001629c38fc98852ac

### RV-0003
file: README.md
line: 31
end_line: 
anchor: {"before":["","| Command | What you’ll see |","| --- | --- |"],"selected":["| `:ReviewPR` | Staged and unstaged changes against `HEAD`, including new non-ignored files |"],"after":["| `:ReviewPR origin/main` | Committed changes from the merge base with `origin/main` to `HEAD` |","| `:ReviewSinceLast` | Working tree changes since you marked each file reviewed |","| `:ReviewSinceLast origin/main` | Committed branch changes since you marked each file reviewed |"]}
severity: medium
status: open
author: 
thread: 3ac27f2b37e32b212abd6d550ade810b
created_at: 2026-12-20T23:29:53Z
updated_at: 2026-12-20T23:29:53Z

issue:
test

---
