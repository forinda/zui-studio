# AGENTS.md

Guidance for AI agents (and humans) working in this repo.

## What this is

zui Studio: a visual UI designer (frames you draw and drag on a canvas, docked
panels around it, as in Figma) built as an app on [zui](https://github.com/forinda/z-ui),
the from-scratch Zig desktop UI kit. zui is a package dependency like any app's;
its docs are at https://zui.forinda.org/. Status: pre-alpha.

## Commands

Zig 0.17 only.

```sh
zig build test                    # all tests (-Dtest-filter=<text>); ZUI_UPDATE_GOLDENS=1 writes goldens
zig fmt --check src tools build.zig  # format check (CI)
zig build                         # the app, zui's notices beside it
```

Run both checks before calling work done. Tests never open a window: they drive
`zui.headless.Window`. Don't run `zig build run` from an agent.

## Layout

| Path | What |
|---|---|
| `build.zig`, `build.zig.zon` | the app, its tests (run from the project's folder, where goldens are), zui's notices installed from its named path `licenses` |
| `src/main.zig` | opens the system window and runs the app; pulls in every file's tests |
| `src/App.zig` | the app's state and window: menu bar, toolbar of tools (checkable actions), the dock layout of panels (`zui.builder.dockLayout`), Layers (a tree list), Assets, Properties (number fields, a color button), status bar; the project open (`openProject`, `closeProject`: the studio as its state left it); `init`/`deinit`; File › New Project's dialog (`zui.Form`: name, id, folder; the folder `<projects.root or $HOME/ZuiStudioProjects>/<name>` following the name, `chooserOptions`, `tookParent`); the studio's settings (`useSettings`, `zui.Settings`); Edit › Preferences (Ctrl+,): zui's preferences dialog, its Zig page (the Zig found, the paths chosen) |
| `src/canvas.zig` | the canvas: drawing the document at zoom and pan, selection, Move drags, shape tools draw, Hand pans |
| `src/Document.zig` | the document model, plain data, no UI: nodes (kind, name, rect, fill, parent), add, select, hit test, move, layer order; `Stored`/`store`/`fromStored` (the design file's form, read defensively), `hash` (what an edit changes), `subtree`, `remove`, `duplicate`, `writeNodes`/`paste` (the clipboard's ZON, read defensively) |
| `src/project/Manifest.zig` | a project's manifest, `zui.zon`, plain data, no UI: `load` (untrusted: bounded, ZON's tokens only, unknown fields, ids, paths leaving the project, names twice refused with line and column, zui's `builder.Problem`), `write` (defaults left out, the same bytes again), older formats upgraded a step at a time (`readFile`), a newer one `TooNew`; `.zig`, the project's own toolchain |
| `src/project/build_file.zig` | the generated `build/zui_project.zig` (docs/architecture.md, "The generated build file"): `scan` (the screens folder's `.zon` files and windows' screens, sorted; the assets, icons and styles there), `generate` (the same bytes for the same manifest and folders; screens named alike `NameClash`), `regenerate` (written only when it differs; nothing else of the project) |
| `src/project/Project.zig` | a project open in the studio: its folder, manifest and the studio's state for it in `.zui-studio/state.json` (`zui.Persisted`: layout text, screens open with zoom and scroll, the one shown, the selection; broken kept aside, newer left alone); `App.openProject`/`closeProject` apply and keep it; `saveManifest` (atomic), `setZig`, `addPackage`/`removePackage` (both files as text); `design` (`.zui-studio/design.json`, `saveDesign` after the link check) |
| `src/project/starter.zig` | New Project's starter: `files` (the starter's files for a name and id; zui at the studio's version from its `build.zig.zon`), `create` (a temporary folder renamed into place; a non-empty folder refused unless `add_beside`, nothing written over), `packageName`, `idFromName`, `folderName` |
| `src/project/toolchain.zig` | the Zig projects build with (docs/architecture.md, "The Zig toolchain"): `candidates` (PATH and the usual places, a fake tree in tests), `Probe` (`zig version` through `Sources.spawn`, polled, a time limit), `Choice` (the project's `.zig` over the studio's setting), each problem in words (`Found.say`); `projectZigPath` (a manifest value made whole, never a bare name), `Pin`/`pinOf` (a program's real path and SHA-256, checked by `startPinned` before it runs); `fakeZig` for tests |
| `src/project/packages.zig` | packages (docs/architecture.md, "Packages"): `refusal`/`urlRefusal` (checked before `zig fetch` runs), `withPackage`/`withoutPackage` (zui.zon's `.packages` edited as text), `withoutDependency`/`hashOf` (build.zig.zon's dependency, read with `std.zig.Ast`), `notAPackage`, `zigError` |
| `src/project/build_run.zig` | Build and Run (docs/architecture.md, "Build and Run"): `Job` (`zig build` / `zig build run` in the project's folder through `/bin/sh` (cd, then a session of its own), output to a bound, `stop` killing its process group, `say` in words), `diagnostics` (Zig's `path:line:col: error:` lines) |
| `src/project/project.zig`, `tools/project.zig` | the project code for the command line: `zig build project -- regenerate <dir>`, `-- new <dir> <name> <id>` |
| `testdata/project/`, `testdata/bad_screen/` | projects `zig build test` builds as a person would, offline (`--system` the studio's `zig-pkg`): one with a screen, an asset, an icon and a package whose tests pass, one whose screen doesn't fit its `App` (the error must name the file); New Project's starter is written and built the same way |
| `src/tests.zig` | headless tests: panels, selection, Properties, drags, tools, accessibility audit, golden, a project's state kept, New Project, Preferences › Zig |
| `testdata/` | goldens (`studio.png`) |
| `docs/architecture.md` | the architecture of a zui Studio project: the layout on disk, the `zui.zon` manifest, the generated `build/zui_project.zig` and `project` module, packages through `zig fetch`, Build and Run, build-time and (later) editor plugins |
| `docs/research.md` | what a desktop design tool needs, from Figma, Penpot, Lunacy, Godot's project manager, Zed and VS Code, and what zui offers for it; the epics filed from it |
| `.claude/` | agents, the `story` skill and hooks (below) |

## Rules

- **No dependency but zui.** Something zui lacks: work around it simply here and file it on forinda/z-ui.
- **The document is plain data.** No UI in `Document.zig`; panels read and edit it.
- **Tests first.** Model logic gets unit tests; UI behavior headless tests through `zui.testing` finders.
- **Explain as you go.** Every file starts with a `//!` header; public declarations get `///` docs.
- **Keep it small.** Deliberate shortcuts get a `ponytail:` comment naming the limit and the upgrade path.
- **Commits:** conventional commits with a scope (`feat(canvas):`, `fix(layers):`). No AI attribution in commits, PRs, issues or files.

## Work tracking

Epics (label `epic`) hold stories (label `story`) as sub-issues; every story belongs to one milestone (`studio
v0.1.0`: usable for one-window designs: projects, splash, docks, assets, save and load, undo; `studio v0.2.0`: the
rest). A story's body says what and why, a "Done when" list (tests included) and "Depends on" (other stories,
z-ui issues). Something zui lacks is a story on forinda/z-ui ("Found planning zui Studio (forinda/zui-studio#N)"),
linked from the studio story.

Stories are built in batches: one branch, `batch-<name>` from main, in the repo's own folder (no worktrees, no other
clones); each story a commit (or a few) on it in turn; no PR per story. Once the whole batch is built and the full
test run passes, one PR batch→main summarizes every story, a `Closes #<N>` line for each.

## Agents

Claude Code setup in `.claude/`:

- **Agents** (`agents/`): `studio-planner` (read-only; plans a story from its issue, decisions for the maintainer
  first, zui gaps as z-ui stories to file), `studio-builder` (builds a story tests first on the batch branch, left
  uncommitted for the main session; zui is a package it never edits), `studio-reviewer` (read-only; a design tool's
  UX, accessibility through `zui.testing.audit`, headless tests and goldens, zui used rather than reinvented).
- **Skills** (`skills/`): `story` (a story from issue to the batch's PR).
- **Hooks** (`settings.json`, scripts in `hooks/`): `zig fmt --check` on each edited `.zig` file; for the planner and
  reviewer (in their frontmatter), `read-only-bash.sh`: Bash commands that only read.
