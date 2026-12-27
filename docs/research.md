# What a desktop design tool needs

Research behind the studio's epics: how desktop design tools and editors do startup, projects, the workspace,
assets, the toolchain and agents, and what zui already gives for each. Issue numbers are forinda/zui-studio's
unless named otherwise.

## Startup

- **Never a blank window.** zui draws its first frame with its bundled Inter before any font is scanned, so the
  studio can show a splash (mark, version, a progress bar with a line saying what it does) while the font catalog,
  recent projects, the session and assets load off the frame thread. zui has the pieces (`run`'s `Io`, `Assets`,
  `Persisted`, `progress`) but no general background task for an app's own work: forinda/z-ui (see Epics below).
- **Restore the session.** Zed's `restore_on_startup` offers the last session, the last workspace or none
  ([Zed: workspace persistence](https://zed.dev/docs/workspace-persistence)). VS Code backs up unsaved files as you
  type and restores them after a crash, its "hot exit"
  ([VS Code blog](https://code.visualstudio.com/blogs/2016/11/30/hot-exit-in-insiders),
  [working copies](https://github.com/microsoft/vscode/wiki/Working-Copies)). The studio does both with
  `zui.Persisted` (versioned, crash-safe, a broken file kept aside).
- **First run.** A welcome once: theme, whether a Zig toolchain was found, a sample project (zui's tasks example has
  a first-run splash to copy).

## Projects

- **Format.** Penpot's `.penpot` is a ZIP of JSON (a manifest with the format version and features, then pages,
  components, tokens) and media; version 3 is current and older ones are still imported
  ([Penpot file format](https://help.penpot.app/user-guide/export-import/penpot-file-format/)). Lunacy keeps local
  files offline and cloud ones elsewhere, with autosave for the cloud only
  ([Lunacy cloud documents](https://lunacy.docs.icons8.com/clouddocs), [FAQ](https://lunacy.docs.icons8.com/faq)).
  The studio's choice: a folder (manifest `zui-studio.json` through `zui.Persisted`, `screens/*.zon` as zui screens,
  `assets/`), so a project sits in git and its screens are what an app loads. Godot's project is the same idea, a
  folder named by its `project.godot`.
- **Project manager.** Godot's lists recent projects, imports a folder and scans a folder for projects; projects
  moved show as missing, and a scan finds them again
  ([Godot: using the project manager](https://docs.godotengine.org/en/stable/tutorials/editor/project_manager.html),
  [Godot Manager's scan for missing projects](https://eumario.itch.io/godot-manager/devlog/712419/release-v024)).
  The studio: recent with thumbnails, pinned, missing with Locate and Remove, Scan Folder, new from a template.
- **Autosave** on by default, atomic writes, a failed save said in an info bar and retried.

## Workspace: panels and docks

- Zed has three docks (left, right, bottom) and zoom for panes and docks
  ([Zed's panel system](https://zed.dev/blog/new-panel-system)); VS Code and Figma let panels float in windows.
- zui's `DockLayout` already does splits, tab stacks, drag to dock, detach to windows and saving; its `Dock` areas
  have menus, maximize and F6. What the stacks lack (a menu, maximize, F6, reopening a closed panel) is a z-ui
  story. The studio adds layouts per project and global, presets (Design, Prototype, Code) and Reset Layout.

## Assets

- Figma's Assets tab shows the file's components and those of added libraries; styles and variables are applied
  from each property's picker ([Figma: layers and assets](https://help.figma.com/hc/en-us/articles/360039831974)).
  Penpot exports a file with its libraries, embedded, or as plain objects.
- The studio: the project's `assets/` folder in the Assets panel (every format `zui.media` reads, SVG, PDF, Lucide
  icons), imported by drop, paste or the file chooser, one copy per hash, missing and renamed files found again,
  colors and styles as a `zui.Styles` file, project fonts (a z-ui story: fonts at run time), and `assetSet` on export.
  Thumbnails need a z-ui story (an image shrunk to a size; a screen drawn off-window).

## Zig toolchain

- VS Code's Zig extension looks up `zig` and `zls` on `PATH` by default, with `zig.path` and `zig.zls.path` to
  override ([vscode-zig changelog](https://github.com/ziglang/vscode-zig/blob/master/CHANGELOG.md)); ZLS warns when
  its version and Zig's disagree; zvm keeps versions in `~/.zvm/bin` and reads `minimum_zig_version` from
  `build.zig.zon` ([zvm](https://raw.githubusercontent.com/hendriknielaender/zvm/main/README.md)).
- The studio: detect on `PATH` and the usual places, run `zig version` through `Sources.spawn` with a time limit,
  require 0.17, a global path and a per-project override, ZLS optional; problems in words.

## Agents

- Figma's MCP server: `get_metadata` (layer ids, names, types, positions, sizes), `get_screenshot`,
  `get_design_context`, and writes through its Plugin API (`use_figma`)
  ([tools](https://developers.figma.com/docs/figma-mcp-server/tools-and-prompts),
  [write to canvas](https://developers.figma.com/docs/figma-mcp-server/write-to-canvas)).
- Penpot's official MCP server drives its Plugin API from a plugin running in the tab
  ([Penpot MCP](https://help.penpot.app/mcp/)); community ones add a read-only mode.
- Blender's MCP bridges talk to an add-on over a local socket, JSON a line, with no authentication and a warned
  `execute_python` ([blender-mcp](https://lobehub.com/mcp/albertshkhyan-blender-mcp)).
- Zed speaks ACP to agents and MCP to their tools ([ACP](https://zed.dev/acp)).
- zui has the transport: the debug server (JSON-RPC on a 0600 socket in `$XDG_RUNTIME_DIR/zui/`, `ZUI_DEBUG=1`),
  `zui-mcp` (screenshot, tree, click, type, key, scroll, wait_idle, audit, logs, events, about, actions, fire,
  values, get, set), the `zui` CLI and `discover`. Missing: app-defined methods and tools with schemas, app events in
  the stream, and the app seeing who's connected and refusing writes: z-ui stories. The studio adds every command
  as an action, the document as JSON, undoable edits, events, an indicator and read-only mode.

## zui's own designer plan

forinda/z-ui#720 (E38, UI documents and a drag-and-drop designer) planned a designer inside zui's epic
(#728–#731: canvas, palette, outline and inspector, open and save). The studio is that designer as its own app;
#722 (a widget registry) and #726 (a property editor from a widget's options) are what the studio's Properties
panel will build on for widget nodes.

## Epics

- #10 [S1] Startup: splash, first run and a restored session
  - #18 Splash while startup work loads (v0.1.0)
  - #19 Restore the last session after a quit or a crash (v0.1.0)
  - #20 First-run welcome (v0.1.0)
- #11 [S2] Projects: a project format, the project manager, autosave
  - #21 A project format: a folder, a manifest, screens and assets (v0.1.0)
  - #22 Autosave, unsaved changes and closing (v0.1.0)
  - #23 Project manager: recent, pinned and missing projects (v0.1.0)
  - #24 New project from a template (v0.2.0)
  - #25 A project a window (v0.2.0)
- #12 [S3] Workspace: panels and docks
  - #26 Layouts saved per project and globally; Reset Layout (v0.1.0)
  - #27 Workspace presets: Design, Prototype, Code (v0.1.0)
  - #28 Panel menus, maximize, and closed panels brought back (v0.1.0)
  - #29 The keyboard across panels (v0.1.0)
  - #30 Panels in windows of their own (v0.2.0)
- #13 [S4] Asset library: media, fonts, colors and styles
  - #9 A real Assets panel (v0.1.0)
  - #31 Import assets: drop, paste, file chooser; one copy each (v0.1.0)
  - #32 Missing and renamed assets (v0.2.0)
  - #33 Colors and styles as a zui.Styles file (v0.2.0)
  - #34 Fonts in the project (v0.2.0)
  - #35 Assets embedded in the exported app (v0.2.0)
- #14 [S5] Canvas and documents: editing, files and undo
  - #1 Save and load designs as zui screen files (v0.1.0)
  - #2 Undo and redo through zui.History (v0.1.0)
  - #3 Resize handles on the selection (v0.1.0)
  - #4 Snapping and smart guides (v0.2.0)
  - #5 Multi-select and marquee selection (v0.2.0)
  - #6 Edit text nodes in place (v0.2.0)
  - #7 Wheel pan and zoom on the canvas (v0.1.0)
  - #36 Delete, duplicate, copy and paste nodes (v0.1.0)
- #15 [S6] Zig toolchain and code: settings, export, build
  - #37 Zig toolchain settings: found, checked, overridable (v0.2.0)
  - #8 Export a design as Zig builder code (v0.2.0)
  - #38 Build and run the exported app (v0.2.0)
- #16 [S7] App shell: preferences, shortcuts, theme, logging
  - #39 Preferences dialog (v0.1.0)
  - #40 Keyboard shortcuts dialog (v0.1.0)
  - #41 Theme, high contrast and reduced motion followed (v0.1.0)
  - #42 Logs a person can read (v0.2.0)
- #17 [S8] Agent-ready studio: AI agents reading and editing designs live
  - #43 Every studio command an action agents can fire (v0.1.0)
  - #44 The document readable by agents (v0.1.0)
  - #45 Wiring an agent: zui-mcp set up and documented (v0.1.0)
  - #46 Editing operations for agents, undoable (v0.2.0)
  - #47 Screenshots and exports on request (v0.2.0)
  - #48 Live events for agents following the design (v0.2.0)
  - #49 A person in control: an indicator and read-only mode (v0.2.0)

z-ui stories filed: forinda/z-ui#1022 (core: background work with progress heard in frames (a startup splash)), forinda/z-ui#1023 (platform: the desktop's recently used files (recently-used.xbel)), forinda/z-ui#1024 (media and render: thumbnails of images and of a screen), forinda/z-ui#1025 (widgets: dock layout stacks: a menu, maximize and F6), forinda/z-ui#1026 (font: an app's own font files at run time), forinda/z-ui#1027 (debug: app-defined methods and tools with schemas, exposed by zui-mcp), forinda/z-ui#1028 (debug: an app's own events in the events stream), forinda/z-ui#1029 (debug: the app sees who is connected and can refuse writes); linked: forinda/z-ui#1017, #1019.
