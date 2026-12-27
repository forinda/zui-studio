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
zig build test                    # all tests; ZUI_UPDATE_GOLDENS=1 writes goldens
zig fmt --check src build.zig     # format check (CI)
zig build                         # the app, zui's notices beside it
```

Run both checks before calling work done. Tests never open a window: they drive
`zui.headless.Window`. Don't run `zig build run` from an agent.

## Layout

| Path | What |
|---|---|
| `build.zig`, `build.zig.zon` | the app, its tests (run from the project's folder, where goldens are), zui's notices installed from its named path `licenses` |
| `src/main.zig` | opens the system window and runs the app; pulls in every file's tests |
| `src/App.zig` | the app's state and window: menu bar, toolbar of tools (checkable actions), the dock layout of panels (`zui.builder.dockLayout`), Layers (a tree list), Assets, Properties (number fields, a color button), status bar |
| `src/canvas.zig` | the canvas: drawing the document at zoom and pan, selection, Move drags, shape tools draw, Hand pans |
| `src/Document.zig` | the document model, plain data, no UI: nodes (kind, name, rect, fill, parent), add, select, hit test, move, layer order |
| `src/tests.zig` | headless tests: panels, selection, Properties, drags, tools, accessibility audit, golden |
| `testdata/` | goldens (`studio.png`) |

## Rules

- **No dependency but zui.** Something zui lacks: work around it simply here and file it on forinda/z-ui.
- **The document is plain data.** No UI in `Document.zig`; panels read and edit it.
- **Tests first.** Model logic gets unit tests; UI behavior headless tests through `zui.testing` finders.
- **Explain as you go.** Every file starts with a `//!` header; public declarations get `///` docs.
- **Keep it small.** Deliberate shortcuts get a `ponytail:` comment naming the limit and the upgrade path.
- **Commits:** conventional commits with a scope (`feat(canvas):`, `fix(layers):`). No AI attribution in commits, PRs, issues or files.
