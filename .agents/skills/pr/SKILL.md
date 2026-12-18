---
name: pr
description: >-
  Use when opening, updating, or writing a GitHub pull request, or when the
  user runs /pr. This includes screenshots, before/after images, and UI
  captures for a pull request. Never commit screenshot files. Attach them
  with gh --attach. The steps are in AGENTS.md.
---

# Pull requests

Use this skill for pull request work in this repo.

## Screenshots

Read the section "PR screenshots: attach, never commit" in AGENTS.md.
Follow that section.

Save each shot under `/tmp`. Attach it with `gh pr edit --attach`.
Delete the local file after the upload. Before the push, run
`Scripts/check-no-screenshots.sh`. It fails on a tracked screenshot.
