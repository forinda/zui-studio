---
name: story
description: Build one zui Studio story from its issue to its commit on the batch branch - plan, tests first, implement, verify, review; the batch's one PR once all its stories are in. Use when asked to build, implement or pick up a story (an issue number in forinda/zui-studio).
---

# Building a zui Studio story

One story, one commit (or a few) on the batch's branch; one pull request for the whole batch, opened once all its
stories are in. The issue's "Done when" list is the bar.

## 1. Read

- The issue and its comments: `gh api repos/forinda/zui-studio/issues/<N> --jq '.title,.body'` and
  `gh api repos/forinda/zui-studio/issues/<N>/comments --jq '.[].body'`; its epic; its "Depends on" (a z-ui issue
  still open: the story waits, or a `ponytail:` stand-in the plan agreed).
- `AGENTS.md` (rules, layout rows for every file the story touches), `docs/research.md`.
- zui at the pinned version: `zig-pkg/z_ui-*/` (its `AGENTS.md`), https://zui.forinda.org/. Reuse what it has.

## 2. Branch and plan

- On the batch's branch (`batch-<name>`, made from `main` for the batch's first story) in the studio's own folder:
  no worktrees, no other clones, no branch per story.
- Medium or large story (more than one file of real logic, a file format, a new panel): run `studio-planner` first.
  Save its report to `docs/superpowers/plans/<issue>-<name>.md` (gitignored). Bring its "Decisions for the
  maintainer" to the maintainer before building on them; file its z-ui stories (label `story`, no milestone) and
  link them from the studio issue.

## 3. Tests first

- Write each test, run it, see it fail on behaviour (a compile error doesn't count: stub first), then the code. Note
  every red result.
- Model logic: unit tests in its file. Behaviour: headless tests in `src/tests.zig` through `zui.testing` finders on
  `zui.headless.Window`. Drawn: goldens in dark, light and high contrast (`ZUI_UPDATE_GOLDENS=1`), looked at.
  `zui.testing.audit` on every new state.
- Edge cases: two events in one frame; out of memory (`std.testing.checkAllAllocationFailures`); files that don't
  read (missing, truncated, hostile, a newer version); a portal or process that never answers; a drag cancelled by
  Escape; undo and redo of every edit.

## 4. Design rules

- The simplest correct design. zui is a package: never edit it; a gap is a z-ui issue and a `ponytail:` stand-in.
- The document is plain data; every edit a `zui.History` step.
- Never block the frame loop: `Sources.spawn` for processes, zui's off-thread loading for files and media.
- `//!` header on every file, `///` on public declarations, `ponytail:` on deliberate limits, `std.log.scoped`.

## 5. Verify

```sh
zig fmt --check src build.zig
zig build test
```

Both by their exit status. Update the `AGENTS.md` rows for what changed, and the README when what the studio does
changes.

## 6. Review

Run `studio-reviewer` on the story's diff (committed: `git diff <story's first commit>^`; uncommitted: `git diff
HEAD -- <files>`). Fix each finding with a test first, or say in the commit and the batch PR why it stands.

## 7. Commit; the batch's pull request

- Conventional commits with a scope (`feat(canvas):`, `fix(projects):`), naming the story (`(#<N>)`). No AI
  attribution lines of any kind.
- No PR per story. Once every story of the batch is committed and the full run passes, push the branch and open one
  PR batch→main: a summary per story, a `Closes #<N>` line for each, the z-ui issues filed along the way. No AI
  attribution in PR bodies. CI's findings are fixed on the same branch.

## 8. Report

What was built; design choices and limits; how each test failed first; z-ui issues filed; the commits (and, at the
batch's end, the PR URL).
