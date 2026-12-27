//! zui Studio's window: a menu bar, a toolbar of tools, the panels in a
//! dock layout (Layers and Assets as tabs on the left, the canvas in the
//! middle, Properties on the right; their tabs dragged to rearrange
//! them, as in Figma or an IDE), a status bar. Built each frame from the
//! app's state with `zui.builder`; the panels are `custom` nodes on
//! zui's widget functions.

const std = @import("std");
const zui = @import("zui");
const Document = @import("Document.zig");
const canvas = @import("canvas.zig");
const Project = @import("project/Project.zig");
const Manifest = @import("project/Manifest.zig");
const starter = @import("project/starter.zig");
const toolchain = @import("project/toolchain.zig");
const build_run = @import("project/build_run.zig");
const build_file = @import("project/build_file.zig");
const packages = @import("project/packages.zig");
const log = std.log.scoped(.studio);

const App = @This();
const Ui = zui.builder.Ui(App);
const w = zui.widgets;
const Rect = zui.DrawList.Rect;

/// What a press on the canvas does.
pub const Tool = enum { move, frame, rectangle, ellipse, text, hand };

gpa: std.mem.Allocator,
doc: Document = .sample(),
/// Undo and redo of the edits that are steps: delete, duplicate, cut and
/// paste (`DocChange`: the document before and after).
// ponytail: whole-document snapshots (~15 KB a step, 100 steps), and
// moves and property edits aren't steps yet: those come with #2.
history: History,
/// A paste waits for another app's data (`Frame.pasteData` null until a
/// paste event).
paste_wanted: bool = false,
tool: Tool = .move,
/// Canvas zoom: 1 is 100 %.
zoom: f32 = 1,
/// Where the document's origin is in the canvas, logical pixels at 1x.
pan: [2]f32 = .{ 48, 48 },
/// The panels' arrangement, rearranged by dragging their tabs.
layout: w.DockLayout = initial_layout,
about_open: bool = false,
/// A press on the canvas being dragged (`canvas.zig`).
drag: canvas.Drag = .{},
/// The project open, if any: its manifest and the studio's state for it.
project: ?Project = null,
/// New Project's dialog: shown, its form, the id the name last gave (the
/// id follows the name until the person edits it), what it says, the
/// folder chosen again knowing it isn't empty, the folder dialog asked.
new_open: bool = false,
new_form: NewForm,
new_auto_id: std.ArrayList(u8) = .empty,
new_note: std.ArrayList(u8) = .empty,
new_confirmed: std.ArrayList(u8) = .empty,
new_choosing: ?u32 = null,
/// The folder the name last gave (it follows the name until the person
/// edits it), and the parent a folder dialog picked (none: the root).
new_auto_folder: std.ArrayList(u8) = .empty,
new_parent: std.ArrayList(u8) = .empty,
/// The home folder (`$HOME`, borrowed); null: none, no default folder.
home: ?[]const u8 = null,
/// Where `chooserOptions`' root is written.
root_buf: [std.fs.max_path_bytes]u8 = undefined,
/// Where Zig is looked for (`main` fills it from the environment).
places: toolchain.Places = .{},
/// The studio's own settings (`zui.Settings`, in its config folder);
/// null: none kept (tests, or no config folder).
settings: ?zui.Settings = null,
/// The Zig projects are built with, being looked for or found.
zig: toolchain.Probe,
/// The probe owes a start (the choice or the project changed).
zig_owed: bool = true,
/// The project's own Zig waits for the person's yes (`Use This
/// Project's Zig?` shown), or was refused this session.
zig_ask: bool = false,
zig_declined: bool = false,
/// A yes for this session only (a program inside the project), and the
/// key it answers.
zig_session_key: [28]u8 = undefined,
zig_session_record: std.ArrayList(u8) = .empty,
/// The frame loop's Io, for messages that touch files.
io: ?std.Io = null,
/// The frame loop's sources, kept for `deinit` to stop what runs.
sources: ?*zui.Sources = null,
/// Build and Run: the job running or last run, its output as it came,
/// a second one waiting for the person to stop the first, the last
/// place a listed error asked to open.
job: ?build_run.Job = null,
build_output: std.ArrayList(u8) = .empty,
build_ask: bool = false,
build_pending: build_run.Kind = .build,
build_opened: std.ArrayList(u8) = .empty,
/// Project › Packages: shown, the name and URL typed, what came of the
/// last add or remove in words, the package being added and
/// `build.zig.zon` as it was before (put back if the add fails).
pkg_open: bool = false,
/// Preferences › Editing › Save Automatically.
pref_autosave: bool = true,
pkg_name: std.ArrayList(u8) = .empty,
pkg_url: std.ArrayList(u8) = .empty,
pkg_status: std.ArrayList(u8) = .empty,
pkg_adding: std.ArrayList(u8) = .empty,
pkg_before: ?[]u8 = null,
/// The design as last saved or seen (`Document.hash`): another is an
/// edit. Unsaved edits (autosave off), when autosave saves next,
/// "Save Changes?" shown, the window closed by the app.
doc_hash: ?u64 = null,
unsaved: bool = false,
save_due_ms: ?i64 = null,
close_ask: bool = false,
/// What "Save Changes?" was asked before: the window closing, or
/// another project opening (New Project).
close_then: enum { window, new_project } = .window,
closed: bool = false,
/// A fetch stopped: `build.zig.zon` put back once Zig is gone (kept,
/// with `pkg_before`, while it can't be written: tried again before the
/// next package change, `pkg_restore_failed`).
pkg_stopping: bool = false,
pkg_restore_failed: bool = false,
/// The Zig for all projects as applied (the settings' when there are).
zig_global: std.ArrayList(u8) = .empty,
/// The failed save's info bar shown.
save_bar: bool = false,
/// Preferences: shown, its state, the Zig paths as typed.
prefs_open: bool = false,
prefs: w.Preferences = .{},
pref_zig: std.ArrayList(u8) = .empty,
pref_zig_project: std.ArrayList(u8) = .empty,
pref_zls: std.ArrayList(u8) = .empty,

/// New Project's fields.
pub const NewFields = struct {
    name: std.ArrayList(u8) = .empty,
    id: std.ArrayList(u8) = .empty,
    folder: std.ArrayList(u8) = .empty,
};
const NewForm = zui.Form(NewFields);
const Rule = zui.validate.Rule;
const new_rules = [_]NewForm.PathRules{
    NewForm.rule("name", &.{
        Rule.required.say("Give the app a name."),
        Rule.custom(.{ .check = nameOk }, "A name is up to 255 bytes, with no control characters."),
    }),
    NewForm.rule("id", &.{
        Rule.required.say("Give the app an id, as org.example.notes."),
        Rule.custom(.{ .check = idOk }, "An app id is reverse DNS: two or more parts joined by dots, each of letters, digits, _ or -, none starting with a digit, as org.example.notes."),
    }),
    NewForm.rule("folder", &.{Rule.required.say("Choose a folder for the project.")}),
};

fn nameOk(_: ?*const anyopaque, v: []const u8) bool {
    return starter.validName(v);
}

fn idOk(_: ?*const anyopaque, v: []const u8) bool {
    return Manifest.validAppId(v);
}

/// The studio's state, its project closed.
pub fn init(gpa: std.mem.Allocator) !App {
    return .{ .gpa = gpa, .zig = .init(gpa), .history = .init(gpa, .{}), .new_form = try .init(gpa, .{}, .{ .rules = &new_rules, .show = .blur }) };
}

/// Takes `settings` (the studio's own), the paths they keep shown in
/// Preferences.
pub fn useSettings(app: *App, settings: zui.Settings) !void {
    if (app.settings) |*old| old.deinit();
    app.settings = settings;
    try set(app.gpa, &app.pref_zig, settings.getString(setting_zig) orelse "");
    try set(app.gpa, &app.zig_global, app.pref_zig.items);
    try set(app.gpa, &app.pref_zls, settings.getString(setting_zls) orelse "");
    app.pref_autosave = settings.getBool(setting_autosave) orelse true;
    app.zig_owed = true;
}

/// The settings' keys.
pub const setting_zig = "zig.path";
pub const setting_zls = "zls.path";
pub const setting_autosave = "autosave";
/// Where new projects go, each in a folder of its name.
pub const setting_projects_root = "projects.root";

pub fn deinit(app: *App) void {
    app.closeProject();
    app.history.deinit();
    app.new_form.deinit();
    for ([_]*std.ArrayList(u8){ &app.new_auto_id, &app.new_auto_folder, &app.new_parent, &app.new_note, &app.new_confirmed, &app.pref_zig, &app.pref_zig_project, &app.pref_zls, &app.zig_session_record, &app.build_output, &app.build_opened, &app.pkg_name, &app.pkg_url, &app.pkg_status, &app.pkg_adding, &app.zig_global }) |l| l.deinit(app.gpa);
    if (app.pkg_before) |bytes| app.gpa.free(bytes);
    app.prefs.deinit(app.gpa);
    app.zig.deinit(app.sources);
    if (app.settings) |*st| st.deinit();
    app.* = undefined;
}

/// The panels, by index in the dock layout.
pub const panels = [_]w.DockPanel{
    .{ .id = "layers", .title = "Layers", .closable = false },
    .{ .id = "assets", .title = "Assets", .closable = false },
    .{ .id = "canvas", .title = "Canvas", .closable = false },
    .{ .id = "properties", .title = "Properties", .closable = false },
    .{ .id = "build", .title = "Build", .closable = false },
};
const build_panel = 4;
const canvas_panel = 2;

const initial_layout = blk: {
    @setEvalBranchQuota(10_000);
    break :blk w.DockLayout.parse("(row 1 (stack 0 layers assets) 4 (column 3 (stack 0 canvas) 1 (stack 0 build)) 1 (stack 0 properties))", &panels) catch unreachable;
};

/// A layout saved before a panel was added gets it: Build under the canvas.
fn withEveryPanel(l: w.DockLayout) w.DockLayout {
    var out = l;
    if (out.stackOf(build_panel) == null) {
        const at = out.stackOf(canvas_panel) orelse return initial_layout;
        out.dock(build_panel, at, .bottom) catch return initial_layout;
    }
    return out;
}

/// Shows `panel`'s tab in its stack.
fn bringForward(app: *App, which: u16) void {
    const st = app.layout.stackOf(which) orelse return;
    const n = &app.layout.nodes[st];
    if (std.mem.indexOfScalar(u16, n.panels(), which)) |k| n.active = @intCast(k);
}

pub const Msg = union(enum) { action: []const u8 };

/// One undo step: the document before and after.
pub const DocChange = struct {
    before: Document,
    after: Document,

    /// Does (or redoes) the change: the document after.
    pub fn apply(c: *const DocChange, app: *App) !void {
        app.doc = c.after;
    }

    /// Undoes the change: the document before.
    pub fn revert(c: *const DocChange, app: *App) !void {
        app.doc = c.before;
    }
};
const History = zui.History(*App, DocChange);

/// The actions the menus, the toolbar and the shortcuts fire.
fn actions(app: *const App, f: *zui.Ui.Frame) ![]zui.Action {
    return f.arena.dupe(zui.Action, &.{
        .{ .name = "new", .label = "New", .shortcut = .ctrl(.n) },
        // ponytail: Open is a placeholder, disabled until opening zui
        // screens lands.
        .{ .name = "open", .label = "Open…", .shortcut = .ctrl(.o), .enabled = false },
        .{ .name = "save", .label = "Save", .shortcut = .ctrl(.s), .enabled = app.project != null },
        .{ .name = "undo", .label = "Undo", .shortcut = .ctrl(.z), .enabled = app.history.canUndo() },
        .{ .name = "redo", .label = "Redo", .shortcut = .{ .key = .z, .mods = .{ .ctrl = true, .shift = true } }, .enabled = app.history.canRedo() },
        .{ .name = "zoom_in", .label = "Zoom In", .shortcut = .ctrl(.equal), .enabled = app.zoom < max_zoom },
        .{ .name = "zoom_out", .label = "Zoom Out", .shortcut = .ctrl(.minus), .enabled = app.zoom > min_zoom },
        .{ .name = "zoom_fit", .label = "Zoom to Fit", .shortcut = .ctrl(.@"0") },
        .{ .name = "about", .label = "About zui Studio" },
        .{ .name = "tool_move", .label = "Move", .shortcut = .{ .key = .v }, .checked = app.tool == .move },
        .{ .name = "tool_frame", .label = "Frame", .shortcut = .{ .key = .f }, .checked = app.tool == .frame },
        .{ .name = "tool_rectangle", .label = "Rectangle", .shortcut = .{ .key = .r }, .checked = app.tool == .rectangle },
        .{ .name = "tool_ellipse", .label = "Ellipse", .shortcut = .{ .key = .o }, .checked = app.tool == .ellipse },
        .{ .name = "tool_text", .label = "Text", .shortcut = .{ .key = .t }, .checked = app.tool == .text },
        .{ .name = "tool_hand", .label = "Hand", .shortcut = .{ .key = .h }, .checked = app.tool == .hand },
        .{ .name = "new_project", .label = "New Project…", .shortcut = .{ .key = .n, .mods = .{ .ctrl = true, .shift = true } } },
        .{ .name = "preferences", .label = "Preferences", .shortcut = .ctrl(.comma) },
        .{ .name = "build", .label = "Build", .shortcut = .ctrl(.b), .enabled = app.canBuild() },
        .{ .name = "run", .label = "Run", .shortcut = .{ .key = .f5 }, .enabled = app.canBuild() },
        .{ .name = "stop", .label = "Stop", .shortcut = .{ .key = .f5, .mods = .{ .shift = true } }, .enabled = app.building() },
        .{ .name = "delete", .label = "Delete", .shortcut = .{ .key = .delete }, .enabled = app.doc.selected != null },
        .{ .name = "duplicate", .label = "Duplicate", .shortcut = .ctrl(.d), .enabled = app.doc.selected != null },
        .{ .name = "cut", .label = "Cut", .shortcut = .ctrl(.x), .enabled = app.doc.selected != null },
        .{ .name = "copy", .label = "Copy", .shortcut = .ctrl(.c), .enabled = app.doc.selected != null },
        .{ .name = "paste", .label = "Paste", .shortcut = .ctrl(.v) },
        .{ .name = "packages", .label = "Packages…", .shortcut = .{ .key = .p, .mods = .{ .ctrl = true, .shift = true } }, .enabled = app.project != null },
    });
}

pub const min_zoom = 0.1;
pub const max_zoom = 8;

pub fn update(app: *App, f: *zui.Ui.Frame, msg: Msg) !void {
    const name = msg.action;
    const eql = std.mem.eql;
    if (std.mem.startsWith(u8, name, "new_")) return app.newProject(f, name);
    if (std.mem.startsWith(u8, name, "build_open_")) return app.openDiag(f, name["build_open_".len..]);
    if (eql(u8, name, "build") or eql(u8, name, "run")) return app.startJob(f, if (eql(u8, name, "run")) .run else .build);
    if (eql(u8, name, "stop")) return app.stopJob();
    if (eql(u8, name, "packages")) app.pkg_open = app.project != null;
    if (eql(u8, name, "save")) {
        _ = app.saveNow();
        return;
    }
    if (eql(u8, name, "close_save")) {
        app.close_ask = false;
        if (app.saveNow()) return app.afterAsk(f);
        return;
    }
    if (eql(u8, name, "close_discard")) {
        app.close_ask = false;
        app.unsaved = false;
        app.save_due_ms = null;
        return app.afterAsk(f);
    }
    if (eql(u8, name, "close_cancel")) app.close_ask = false;
    if (eql(u8, name, "pkg_add")) return app.addPackage(f);
    if (std.mem.startsWith(u8, name, "pkg_remove_")) return app.removePackage(f, name["pkg_remove_".len..]);
    if (eql(u8, name, "build_cancel")) app.build_ask = false;
    if (eql(u8, name, "build_restart")) {
        app.build_ask = false;
        app.stopJob();
        return app.startJob(f, app.build_pending);
    }
    if (std.mem.startsWith(u8, name, "pref_")) {
        // The probe starts again in the next frame: ask for it.
        f.redrawIn(1);
        return app.preference(name, f.time_ms);
    }
    if (eql(u8, name, "new")) app.doc = .{};
    if (eql(u8, name, "undo")) {
        _ = app.history.undo(app) catch |e| log.warn("undo failed: {t}", .{e});
        return;
    }
    if (eql(u8, name, "redo")) {
        _ = app.history.redo(app) catch |e| log.warn("redo failed: {t}", .{e});
        return;
    }
    if (eql(u8, name, "delete") or eql(u8, name, "cut")) {
        const i = app.doc.selected orelse return;
        if (eql(u8, name, "cut")) try app.copyNode(f, i);
        var after = app.doc;
        after.remove(i);
        return app.step(after);
    }
    if (eql(u8, name, "copy")) return app.copyNode(f, app.doc.selected orelse return);
    if (eql(u8, name, "duplicate")) {
        var after = app.doc;
        _ = after.duplicate(app.doc.selected orelse return, 10, 10) catch return log.info("the design is full: not duplicated", .{});
        return app.step(after);
    }
    if (eql(u8, name, "paste")) return app.pasteNow(f);
    if (eql(u8, name, "zoom_in")) app.zoom = @min(max_zoom, app.zoom * 1.25);
    if (eql(u8, name, "zoom_out")) app.zoom = @max(min_zoom, app.zoom / 1.25);
    if (eql(u8, name, "zoom_fit")) {
        app.zoom = 1;
        app.pan = .{ 48, 48 };
    }
    if (eql(u8, name, "about")) app.about_open = true;
    if (eql(u8, name, "preferences")) app.prefs_open = true;
    if (std.mem.startsWith(u8, name, "tool_")) {
        if (std.meta.stringToEnum(Tool, name["tool_".len..])) |t| app.tool = t;
    }
}

/// Whether Build and Run can start: a project open and a usable Zig.
fn canBuild(app: *const App) bool {
    return app.project != null and app.zig.usable() != null;
}

fn building(app: *const App) bool {
    return if (app.job) |*j| j.running() else false;
}

/// Build or Run in the project's folder: the build file regenerated
/// first; one already running asked about first.
fn startJob(app: *App, f: *zui.Ui.Frame, kind: build_run.Kind) !void {
    if (app.building()) {
        app.build_pending = kind;
        app.build_ask = true;
        return;
    }
    const p = app.project orelse return;
    const s = f.sources orelse return;
    const io = f.io orelse return;
    if (app.zig.usable() == null) return;
    app.fetchStopped(true);
    // The stopped fetch's backup still to put back: its job kept until then.
    if (app.pkg_stopping) {
        app.build_output.clearRetainingCapacity();
        app.bringForward(build_panel);
        return app.buildNote("{s} waits: build.zig.zon couldn't be put back as it was after the stopped fetch. It's tried again first.", .{kind.words()});
    }
    var pin: toolchain.Pin = undefined;
    const zig = app.zig.usableVerified(io, &pin) orelse {
        // Not the program allowed any more: not run, asked about again.
        app.build_output.clearRetainingCapacity();
        app.bringForward(build_panel);
        try app.buildNote("“{s}” changed since it was allowed, so it wasn't run.", .{app.zig.usable().?});
        app.zig_session_record.clearRetainingCapacity();
        app.zig_owed = true;
        f.redrawIn(1);
        return;
    };
    // The file checked, held open until the job has started.
    defer pin.close();
    app.build_output.clearRetainingCapacity();
    app.bringForward(build_panel);
    var dir = std.Io.Dir.cwd().openDir(io, p.path, .{}) catch |e| return app.buildNote("The project's folder doesn't open ({t}).", .{e});
    defer dir.close(io);
    var problem: Manifest.Problem = .{};
    defer problem.deinit();
    _ = build_file.regenerate(app.gpa, io, dir, &problem) catch |e| {
        if (e == error.OutOfMemory) return e;
        if (problem.diag.errors.len > 0) return app.buildNote("{f}", .{problem.fmt("zui.zon")});
        return app.buildNote("build/zui_project.zig couldn't be written ({t}).", .{e});
    };
    app.job = build_run.Job.start(s, io, kind, zig, p.path) catch |e| return app.buildNote("{s} couldn't start ({t}).", .{ kind.words(), e });
    f.redrawIn(1);
}

fn stopJob(app: *App) void {
    const s = app.sources orelse return;
    if (app.job) |*j| {
        if (j.running() and j.kind == .fetch) app.pkg_stopping = true;
        j.stop(s);
    }
}

/// A stopped fetch finished: `build.zig.zon` as it was before, once Zig
/// can't write it any more (gone; `wait`: waited for, briefly).
fn fetchStopped(app: *App, wait: bool) void {
    if (!app.pkg_stopping) return;
    const pid = if (app.job) |j| j.pid else null;
    if (pid) |id| if (!build_run.gone(id)) {
        if (!wait) return;
        const io = app.io orelse return;
        for (0..200) |_| {
            if (build_run.gone(id)) break;
            std.Io.sleep(io, .fromMilliseconds(10), .awake) catch {};
        } else log.warn("zig fetch still there after Stop: build.zig.zon put back anyway", .{});
    };
    if (app.pkg_before) |before| if (app.project) |p| if (app.io) |io| {
        Project.writeAtomic(io, p.path, "build.zig.zon", before) catch |e| {
            // Kept to put back before the next change.
            log.warn("build.zig.zon not put back: {t}", .{e});
            app.pkg_restore_failed = true;
            app.pkg_status.clearRetainingCapacity();
            app.pkg_status.print(app.gpa, "Stopped, but build.zig.zon couldn't be put back as it was ({t}): it's tried again before the next package change.", .{e}) catch {};
            return;
        };
    };
    app.pkg_stopping = false;
    app.pkg_restore_failed = false;
    if (app.pkg_before) |before| app.gpa.free(before);
    app.pkg_before = null;
    app.pkg_status.clearRetainingCapacity();
    app.pkg_status.print(app.gpa, "Stopped: {s} wasn't added.", .{app.pkg_adding.items}) catch {};
    app.pkg_adding.clearRetainingCapacity();
}

/// Whether a package change must wait: something runs, or a stopped
/// fetch is still being undone.
fn pkgBusy(app: *const App) bool {
    return app.building() or (app.pkg_stopping and !app.pkg_restore_failed);
}

/// A line of the Build panel's own, in place of output.
fn buildNote(app: *App, comptime fmt: []const u8, args: anytype) !void {
    try app.build_output.print(app.gpa, fmt ++ "\n", args);
}

/// The job's output and exit taken; the panel brought forward when it
/// failed; frames asked while it runs.
fn pollJob(app: *App, f: *zui.Ui.Frame) void {
    const s = f.sources orelse return;
    const j = if (app.job) |*j| j else return;
    if (app.pkg_stopping and !app.pkg_restore_failed) {
        app.fetchStopped(false);
        if (app.pkg_stopping) f.redrawIn(10);
    }
    if (!j.running()) return;
    _ = j.poll(app.gpa, s, f.exits, &app.build_output);
    if (j.running()) f.redrawIn(100) else if (j.kind == .fetch) app.fetched(f) else if (j.failed()) app.bringForward(build_panel);
}

/// `after` as the document, one undo step.
fn step(app: *App, after: Document) !void {
    try app.history.do(app, .{ .before = app.doc, .after = after });
}

/// Node `i` on the clipboard: the studio's nodes as ZON, the same as
/// text for other apps.
// ponytail: no PNG of them beside it: drawing nodes off the window
// (`Ui.toBitmap`) is newer than zui v0.15.0.
fn copyNode(app: *App, f: *zui.Ui.Frame, i: u16) !void {
    var out: std.Io.Writer.Allocating = .init(f.arena);
    try app.doc.writeNodes(i, &out.writer);
    _ = try f.copyData(&.{
        .{ .mime = Document.clip_mime, .data = out.written() },
        .{ .mime = "text/plain;charset=utf-8", .data = out.written() },
    });
}

/// Where a paste goes: the view's top-left, a little in, in document units.
fn pastePlace(app: *const App) [2]f32 {
    return .{ -app.pan[0] / app.zoom + 40 / app.zoom, -app.pan[1] / app.zoom + 40 / app.zoom };
}

/// Ctrl+V: the studio's nodes, else text as a text node; another app's
/// data still being read waits for its paste event.
fn pasteNow(app: *App, f: *zui.Ui.Frame) !void {
    const data = try f.pasteData(&.{ Document.clip_mime, "text/plain;charset=utf-8" }) orelse {
        app.paste_wanted = true;
        return;
    };
    app.paste_wanted = false;
    const at = app.pastePlace();
    var after = app.doc;
    if (std.mem.eql(u8, data.mime, Document.clip_mime)) {
        _ = after.paste(app.gpa, data.data, at[0], at[1]) catch |e| switch (e) {
            error.OutOfMemory => return e,
            else => return log.info("the clipboard's nodes didn't read: {t}", .{e}),
        };
    } else {
        // Text: a text node named by its first line.
        const line = std.mem.trim(u8, data.data[0 .. std.mem.indexOfScalar(u8, data.data, '\n') orelse data.data.len], " \t\r");
        if (line.len == 0 or !std.unicode.utf8ValidateSlice(line)) return;
        var cut = @min(line.len, Document.max_name);
        while (cut > 0 and cut < line.len and (line[cut] & 0xc0) == 0x80) cut -= 1;
        const k = after.add(.text, line[0..cut], .{ .x = at[0], .y = at[1], .w = 200, .h = 40 }, .hex(0x241f31), null) catch return;
        after.select(k);
    }
    try app.step(after);
}

/// Whether edits are saved a moment after they stop (a preference, on
/// by default).
fn autosave(app: *const App) bool {
    return app.pref_autosave;
}

/// A change to the design is an edit: copied into the project's design
/// file, saved `save_delay_ms` later with autosave, else marked unsaved.
fn keepDesign(app: *App, f: *zui.Ui.Frame) void {
    const p = if (app.project) |*p| p else return;
    const h = app.doc.hash();
    if (app.doc_hash == null) app.doc_hash = h;
    if (h != app.doc_hash.?) {
        app.doc_hash = h;
        app.doc.store(app.gpa, &p.design.value) catch |e| log.warn("the design not kept: {t}", .{e});
        p.design.dirty = true;
        app.unsaved = true;
        // A moment after the last edit.
        if (app.autosave()) app.save_due_ms = f.time_ms + p.design.opts.save_delay_ms;
    }
    if (app.save_due_ms) |due| {
        if (f.time_ms >= due) {
            app.save_due_ms = null;
            _ = app.saveNow();
        } else f.redrawIn(@intCast(due - f.time_ms));
    }
}

/// Saves the design now; a failure kept in the design's `save_error`
/// and said in an info bar, the edits kept, tried again at the next
/// change. Whether it saved.
fn saveNow(app: *App) bool {
    const p = if (app.project) |*p| p else return false;
    app.doc.store(app.gpa, &p.design.value) catch |e| {
        log.warn("the design not kept: {t}", .{e});
        return false;
    };
    p.saveDesign() catch |e| {
        log.info("the design not saved: {t}", .{e});
        if (p.design.save_error == null) p.design.save_error = error.AccessDenied;
        app.save_bar = true;
        return false;
    };
    app.unsaved = false;
    app.save_bar = false;
    return true;
}

fn closeNow(app: *App, f: *zui.Ui.Frame) void {
    app.closed = true;
    f.closeWindow();
}

/// Autosave's pending save made now; whether nothing is left unsaved.
fn settle(app: *App) bool {
    if (app.save_due_ms != null) {
        app.save_due_ms = null;
        _ = app.saveNow();
    }
    return !app.unsaved;
}

/// "Save Changes?" answered Save (saved) or Don't Save: what it was
/// asked before goes on.
fn afterAsk(app: *App, f: *zui.Ui.Frame) !void {
    switch (app.close_then) {
        .window => app.closeNow(f),
        .new_project => try app.createProject(f),
    }
}

/// What the failed save's bar says.
fn saveWords(app: *const App, ui: *Ui) []const u8 {
    const p = app.project orelse return "";
    const e = p.design.save_error orelse return "";
    return ui.fmt("The design couldn't be saved ({t}). Your changes are kept here and saved again at the next change.", .{e});
}

/// Why Add can't be pressed now, in words; "" when it can.
fn whyNoAdd(app: *const App) []const u8 {
    if (app.zig.usable() == null) return "Choose a Zig 0.17 in Preferences › Zig";
    if (app.pkgBusy()) return "Wait for what's running, or stop it";
    return "";
}

/// Add: the name and URL checked, then `zig fetch --save` in the
/// project's folder, `build.zig.zon` kept to put back.
fn addPackage(app: *App, f: *zui.Ui.Frame) !void {
    const p = if (app.project) |*p| p else return;
    app.fetchStopped(true);
    if (app.pkg_stopping) return;
    if (whyNoAdd(app).len > 0) return;
    const s = f.sources orelse return;
    const io = f.io orelse return;
    app.pkg_status.clearRetainingCapacity();
    const name = std.mem.trim(u8, app.pkg_name.items, " ");
    const url = std.mem.trim(u8, app.pkg_url.items, " ");
    var dir = std.Io.Dir.cwd().openDir(io, p.path, .{}) catch |e| return app.pkg_status.print(app.gpa, "The project's folder doesn't open ({t}).", .{e});
    defer dir.close(io);
    const zon = dir.readFileAlloc(io, "build.zig.zon", app.gpa, .limited(1024 * 1024)) catch |e| return app.pkg_status.print(app.gpa, "build.zig.zon doesn't read ({t}).", .{e});
    var owned = true;
    defer if (owned) app.gpa.free(zon);
    if (packages.refusal(&p.manifest, zon, name) orelse packages.urlRefusal(url)) |why| return app.pkg_status.appendSlice(app.gpa, why);
    var pin: toolchain.Pin = undefined;
    const zig = app.zig.usableVerified(io, &pin) orelse return app.pkg_status.appendSlice(app.gpa, "The Zig chosen changed since it was allowed, so it wasn't run.");
    defer pin.close();
    const save = try std.fmt.allocPrint(f.arena, "--save={s}", .{name});
    app.build_output.clearRetainingCapacity();
    app.job = build_run.Job.startWith(s, io, .fetch, zig, p.path, &.{ "fetch", save, url }) catch |e| return app.pkg_status.print(app.gpa, "zig fetch couldn't start ({t}).", .{e});
    app.pkg_adding.clearRetainingCapacity();
    try app.pkg_adding.appendSlice(app.gpa, name);
    if (app.pkg_before) |old| app.gpa.free(old);
    app.pkg_before = zon;
    owned = false;
    try app.pkg_status.print(app.gpa, "Fetching {s}…", .{name});
    f.redrawIn(1);
}

/// The fetch ended: named in the manifest and the build file made again,
/// or `build.zig.zon` put back as it was and why said.
fn fetched(app: *App, f: *zui.Ui.Frame) void {
    if (app.pkg_adding.items.len == 0) return;
    defer app.pkg_adding.clearRetainingCapacity();
    const before = app.pkg_before orelse return;
    defer {
        app.gpa.free(before);
        app.pkg_before = null;
    }
    const name = app.pkg_adding.items;
    app.pkg_status.clearRetainingCapacity();
    const p = if (app.project) |*p| p else return;
    const io = f.io orelse return;
    var dir = std.Io.Dir.cwd().openDir(io, p.path, .{}) catch return;
    defer dir.close(io);
    const now = dir.readFileAlloc(io, "build.zig.zon", app.gpa, .limited(1024 * 1024)) catch null;
    defer if (now) |n| app.gpa.free(n);
    const ok = app.job.?.status != null and app.job.?.status.? == .exited and app.job.?.status.?.exited == 0;
    const hash = if (now) |n| packages.hashOf(n, name) else null;
    const why: ?[]const u8 = if (!ok)
        packages.zigError(app.build_output.items) orelse "zig fetch failed"
    else if (hash == null)
        "Zig didn't save it to build.zig.zon"
    else if (packages.notAPackage(hash.?))
        null
    else
        "";
    if (why) |text| if (text.len == 0) {
        // Fetched and saved: named in zui.zon, the build file again.
        p.addPackage(name) catch |e| {
            app.putBack(io, p.path, now, before);
            app.pkg_status.print(app.gpa, "{s} couldn't be added: zui.zon not written ({t}).", .{ name, e }) catch {};
            return;
        };
        var problem: Manifest.Problem = .{};
        defer problem.deinit();
        _ = build_file.regenerate(app.gpa, io, dir, &problem) catch |e| log.warn("the build file not written: {t}", .{e});
        app.pkg_status.print(app.gpa, "Added {s}.", .{name}) catch {};
        return;
    };
    app.putBack(io, p.path, now, before);
    if (why) |text|
        app.pkg_status.print(app.gpa, "{s} couldn't be added: {s}.", .{ name, text }) catch {}
    else
        app.pkg_status.print(app.gpa, "{s} isn't a Zig package (it has no build.zig.zon), so it wasn't added.", .{name}) catch {};
}

/// `build.zig.zon` as it was, when Zig changed it.
fn putBack(app: *App, io: std.Io, path: []const u8, now: ?[]const u8, before: []const u8) void {
    _ = app;
    if (now) |n| if (std.mem.eql(u8, n, before)) return;
    Project.writeAtomic(io, path, "build.zig.zon", before) catch |e| log.warn("build.zig.zon not put back: {t}", .{e});
}

/// Remove: out of zui.zon and build.zig.zon, the build file again.
fn removePackage(app: *App, f: *zui.Ui.Frame, name: []const u8) !void {
    const p = if (app.project) |*p| p else return;
    const io = f.io orelse return;
    app.fetchStopped(true);
    if (app.building() or app.pkg_stopping) return;
    app.pkg_status.clearRetainingCapacity();
    p.removePackage(name) catch |e| {
        if (e == error.Unreadable) return app.pkg_status.print(app.gpa, "{s} couldn't be removed: {s}", .{ name, packages.unreadable_words });
        return app.pkg_status.print(app.gpa, "{s} couldn't be removed ({t}).", .{ name, e });
    };
    var dir = std.Io.Dir.cwd().openDir(io, p.path, .{}) catch return;
    defer dir.close(io);
    var problem: Manifest.Problem = .{};
    defer problem.deinit();
    _ = build_file.regenerate(app.gpa, io, dir, &problem) catch |e| log.warn("the build file not written: {t}", .{e});
    try app.pkg_status.print(app.gpa, "Removed {s}.", .{name});
}

/// A listed error clicked: its file opened (the desktop's app for it).
fn openDiag(app: *App, f: *zui.Ui.Frame, index: []const u8) !void {
    const k = std.fmt.parseInt(usize, index, 10) catch return;
    var buf: [build_run.max_diagnostics]build_run.Diag = undefined;
    const ds = build_run.diagnostics(app.build_output.items, &buf);
    if (k >= ds.len) return;
    const p = app.project orelse return;
    const d = ds[k];
    app.build_opened.clearRetainingCapacity();
    if (std.fs.path.isAbsolute(d.path)) try app.build_opened.appendSlice(app.gpa, d.path) else try app.build_opened.print(app.gpa, "{s}/{s}", .{ p.path, d.path });
    // ponytail: opened by the desktop's default app, without its line:
    // a screen opened on the canvas and a source view with the line come
    // with screens saved (#1) and an editor.
    _ = f.openFile(app.build_opened.items) catch |e| log.info("{s} not opened: {t}", .{ app.build_opened.items, e });
}

/// A preference edited: kept (the studio's settings, the project's
/// manifest) and the Zig looked for again.
fn preference(app: *App, name: []const u8, now: i64) !void {
    const eql = std.mem.eql;
    if (eql(u8, name, "pref_autosave")) {
        // Off: a save on its way dropped, the edits unsaved; on: they're
        // saved as an edit is.
        if (!app.pref_autosave) app.save_due_ms = null else if (app.unsaved and app.save_due_ms == null) {
            if (app.project) |p| app.save_due_ms = now + p.design.opts.save_delay_ms;
        }
        // Kept for later runs where the studio has settings.
        const st = if (app.settings) |*st| st else return;
        st.setBool(setting_autosave, app.pref_autosave) catch |e| return log.warn("autosave not kept: {t}", .{e});
        st.save() catch |e| log.warn("the studio's settings not saved: {t}", .{e});
        return;
    }
    if (eql(u8, name, "pref_apply")) {
        // Only Apply takes what's typed: nothing typed on the way is
        // looked at, run or allowed.
        try set(app.gpa, &app.zig_global, app.pref_zig.items);
        if (app.settings) |*st| {
            for ([_]struct { []const u8, []const u8 }{ .{ setting_zig, app.pref_zig.items }, .{ setting_zls, app.pref_zls.items } }) |kv| {
                if (kv[1].len == 0) st.remove(kv[0]) else st.setString(kv[0], kv[1]) catch |e| log.warn("{s} not kept: {t}", .{ kv[0], e });
            }
            st.save() catch |e| log.warn("the studio's settings not saved: {t}", .{e});
        }
        if (app.project) |*p| {
            const typed = app.pref_zig_project.items;
            if (!std.mem.eql(u8, typed, p.manifest.zig orelse "")) {
                p.setZig(typed) catch |e| {
                    log.warn("the project's Zig not saved: {t}", .{e});
                    app.zig_owed = true;
                    return;
                };
                // The person's own choice, applied: allowed as typed.
                if (typed.len > 0) if (app.io) |io| app.allowProjectZig(io, typed);
            }
        }
    } else if (eql(u8, name, "pref_allow_zig")) {
        app.zig_ask = false;
        if (app.project) |p| if (p.manifest.zig) |v| if (app.io) |io| app.allowProjectZig(io, v);
    } else if (eql(u8, name, "pref_deny_zig")) {
        app.zig_ask = false;
        app.zig_declined = true;
    }
    app.zig_owed = true;
}

/// The Zig chosen: the project's when the person allowed it (and
/// the program it must still be), else the studio's. `buf` holds the
/// project's made whole.
fn zigChoice(app: *const App, io: std.Io, buf: []u8, pin: *?toolchain.Pin) toolchain.Choice {
    const allowed = app.allowedProjectZig(io, buf);
    pin.* = if (allowed) |a| a.pin else null;
    return .{
        .project = if (allowed) |a| a.path else null,
        .global = if (app.zig_global.items.len > 0) app.zig_global.items else null,
    };
}

/// What the open project asks of its Zig.
const ZigAsk = struct {
    /// Its `.zig` as written.
    value: []const u8,
    /// Made whole; null: a bare name, never run.
    path: ?[]const u8,
    /// The project's canonical folder (in the caller's buffer).
    dir: []const u8,
    /// The settings' key its approval is kept under: the project's
    /// canonical folder and the value, hashed.
    key: [28]u8,
};

/// The open project's `.zig`, if it names one (`buf` holds the path and
/// the folder).
fn projectZigAsk(app: *const App, io: std.Io, buf: []u8) ?ZigAsk {
    const p = app.project orelse return null;
    const value = p.manifest.zig orelse return null;
    const half = buf.len / 2;
    const dir = buf[half..][0 .. std.Io.Dir.cwd().realPathFile(io, p.path, buf[half..]) catch return null];
    var h = std.hash.Wyhash.init(0);
    h.update(dir);
    h.update(&.{0});
    h.update(value);
    var ask: ZigAsk = .{ .value = value, .path = toolchain.projectZigPath(buf[0..half], dir, value) catch null, .dir = dir, .key = undefined };
    _ = std.fmt.bufPrint(&ask.key, "zig.allowed.{x:0>16}", .{h.final()}) catch unreachable;
    return ask;
}

/// A yes as kept: the value, the program's real path, its SHA-256.
const sep = '\t';

/// The project's Zig, whole, with the program it is, when the person
/// allowed this value for this project and the program is still the
/// one allowed (its real path, its contents); else null (never run).
fn allowedProjectZig(app: *const App, io: std.Io, buf: []u8) ?struct { path: []const u8, pin: toolchain.Pin } {
    const ask = app.projectZigAsk(io, buf) orelse return null;
    const path = ask.path orelse return null;
    const record = if (app.zig_session_record.items.len > 0 and std.mem.eql(u8, &app.zig_session_key, &ask.key))
        app.zig_session_record.items
    else if (app.settings) |st| st.getString(&ask.key) orelse return null else return null;
    var parts = std.mem.splitScalar(u8, record, sep);
    if (!std.mem.eql(u8, parts.next() orelse return null, ask.value)) return null;
    const real = parts.next() orelse return null;
    const hex = parts.next() orelse return null;
    const pin = toolchain.pinOf(io, path) orelse return null;
    var want: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&want, hex) catch return null;
    if (!std.mem.eql(u8, real, pin.real()) or !std.mem.eql(u8, &want, &pin.sha)) return null;
    return .{ .path = path, .pin = pin };
}

/// Keeps the person's yes to the project's Zig `value`, which must be
/// the manifest's now: with the program it is. A program inside the
/// project's folder (a clone can change it) is allowed for the session
/// only, never kept.
fn allowProjectZig(app: *App, io: std.Io, value: []const u8) void {
    var buf: [2 * std.fs.max_path_bytes]u8 = undefined;
    const ask = app.projectZigAsk(io, &buf) orelse return;
    if (!std.mem.eql(u8, ask.value, value)) return;
    const path = ask.path orelse return;
    const pin = toolchain.pinOf(io, path) orelse return log.info("{s} doesn't read: not allowed", .{path});
    app.zig_session_record.clearRetainingCapacity();
    app.zig_session_record.print(app.gpa, "{s}{c}{s}{c}{x}", .{ value, sep, pin.real(), sep, &pin.sha }) catch return;
    app.zig_session_key = ask.key;
    const inside = std.mem.startsWith(u8, pin.real(), ask.dir) and pin.real().len > ask.dir.len and pin.real()[ask.dir.len] == '/';
    if (inside) return;
    const st = if (app.settings) |*st| st else return;
    st.setString(&ask.key, app.zig_session_record.items) catch |e| return log.warn("the project's Zig not allowed: {t}", .{e});
    st.save() catch |e| log.warn("the studio's settings not saved: {t}", .{e});
}

/// The open project's `minimum_zig_version`, if it names one.
fn projectMinimum(app: *const App, io: std.Io, buf: *[toolchain.max_minimum]u8) ?[]const u8 {
    const p = app.project orelse return null;
    var dir = std.Io.Dir.cwd().openDir(io, p.path, .{}) catch return null;
    defer dir.close(io);
    const bytes = dir.readFileAlloc(io, "build.zig.zon", app.gpa, .limited(64 * 1024)) catch return null;
    defer app.gpa.free(bytes);
    const text = toolchain.minimumOf(bytes) orelse return null;
    @memcpy(buf[0..text.len], text);
    return buf[0..text.len];
}

/// The Zig probe started when owed, then polled; frames asked while it
/// waits on `zig version`.
fn lookForZig(app: *App, f: *zui.Ui.Frame) !void {
    const s = f.sources orelse return;
    const io = f.io orelse return;
    app.sources = s;
    app.io = io;
    if (app.zig_owed) {
        app.zig_owed = false;
        var min_buf: [toolchain.max_minimum]u8 = undefined;
        var zig_buf: [2 * std.fs.max_path_bytes]u8 = undefined;
        var pin: ?toolchain.Pin = null;
        const choice = app.zigChoice(io, &zig_buf, &pin);
        // A project's Zig not allowed yet is asked about, never run.
        if (choice.project == null and !app.zig_declined) {
            if (app.projectZigAsk(io, &zig_buf)) |ask| app.zig_ask = ask.path != null;
        }
        try app.zig.startPinned(s, io, choice, app.places, app.projectMinimum(io, &min_buf), pin);
    }
    // The real clock, not the frame's: a stepped one (headless) would
    // run past the limit before the program had a chance to answer.
    const now = std.Io.Clock.awake.now(io).toMilliseconds();
    if (app.zig.poll(s, io, now, f.exits)) |ms| f.redrawIn(@intCast(@max(1, ms)));
    // The allowed program changed under its path: looked at again, so
    // the person is asked again.
    if (app.zig.result) |r| if (r.problem) |pr| if (pr == .changed) {
        app.zig_session_record.clearRetainingCapacity();
        app.zig_owed = true;
        f.redrawIn(1);
    };
}

/// What the project's own Zig is, in words.
fn projectZigWords(app: *const App, ui: *Ui, p: Project) []const u8 {
    const value = p.manifest.zig orelse return "Wins over the one for all projects; kept in zui.zon";
    const io = app.io orelse return "";
    var buf: [2 * std.fs.max_path_bytes]u8 = undefined;
    if (app.allowedProjectZig(io, &buf) != null) return "Allowed; wins over the one for all projects";
    if (std.mem.indexOfScalar(u8, value, '/') == null)
        return ui.fmt("“{s}” isn't a path: a project's Zig runs only by its path", .{value});
    return ui.fmt("“{s}” not allowed: the one for all projects is used", .{value});
}

/// What the Zig found is, in words (the frame's arena).
fn zigWords(app: *const App, f: *zui.Ui.Frame) []const u8 {
    const r = app.zig.result orelse return "Looking for Zig…";
    var out: std.Io.Writer.Allocating = .init(f.arena);
    r.say(&out.writer) catch return "";
    return out.written();
}

/// New Project's messages.
fn newProject(app: *App, f: *zui.Ui.Frame, name: []const u8) !void {
    const eql = std.mem.eql;
    const v = &app.new_form.values;
    if (eql(u8, name, "new_project")) {
        try app.new_form.reset(.{});
        for ([_]*std.ArrayList(u8){ &app.new_auto_id, &app.new_auto_folder, &app.new_parent, &app.new_note, &app.new_confirmed }) |l| l.clearRetainingCapacity();
        app.new_open = true;
    } else if (eql(u8, name, "new_name")) {
        // The id follows the name while it is the one the name gave.
        if (eql(u8, v.id.items, app.new_auto_id.items)) {
            var buf: [starter.max_id]u8 = undefined;
            const id = starter.idFromName(&buf, v.name.items);
            try set(app.new_form.gpa, &v.id, id);
            try set(app.gpa, &app.new_auto_id, id);
        }
        // So does the folder.
        if (eql(u8, v.folder.items, app.new_auto_folder.items)) try app.followName();
    } else if (eql(u8, name, "new_choose")) {
        app.new_choosing = f.chooseFile(.folder, app.chooserOptions()) catch |e| blk: {
            try app.say("No folder dialog here ({t}): type the folder's path.", .{e});
            break :blk null;
        };
    } else if (eql(u8, name, "new_cancel")) {
        app.new_open = false;
    } else if (eql(u8, name, "new_create")) {
        try app.createProject(f);
    }
}

fn set(gpa: std.mem.Allocator, l: *std.ArrayList(u8), text: []const u8) !void {
    l.clearRetainingCapacity();
    try l.appendSlice(gpa, text);
}

/// What New Project says, in words.
fn say(app: *App, comptime fmt: []const u8, args: anytype) !void {
    app.new_note.clearRetainingCapacity();
    try app.new_note.print(app.gpa, fmt, args);
}

/// Create: the form checked, the starter written (a folder that isn't
/// empty only once chosen again), the project opened.
fn createProject(app: *App, f: *zui.Ui.Frame) !void {
    if (!try app.new_form.submit(f)) return;
    defer app.new_form.finish();
    const v = &app.new_form.values;
    const path = v.folder.items;
    const io = f.io orelse return app.say("The project can't be written from here.", .{});
    // The project open replaced: its unsaved changes asked about first.
    if (app.project != null and !app.settle()) {
        app.close_then = .new_project;
        app.close_ask = true;
        return;
    }
    const existing: starter.Existing = if (std.mem.eql(u8, path, app.new_confirmed.items)) .add_beside else .refuse;
    app.makeRoot(io, path);
    var left: starter.Leftover = .{};
    starter.create(app.gpa, io, path, .{ .name = v.name.items, .id = v.id.items, .left = &left }, existing) catch |e| return switch (e) {
        error.PartlyInstalled => app.say("The project couldn't be added to “{s}”, and these of its files couldn't be taken back out: {s}. Remove them by hand.", .{ path, left.names() }),
        error.NotEmpty => {
            try set(app.gpa, &app.new_confirmed, path);
            try app.say("“{s}” isn't empty. Press Create again to add the project beside what's there: nothing in it is written over.", .{path});
        },
        error.WouldOverwrite => app.say("“{s}” already holds files a project has (zui.zon, build.zig, src…): choose another folder.", .{path}),
        error.AccessDenied, error.PermissionDenied => app.say("zui Studio may not write in “{s}”.", .{path}),
        error.NoSpaceLeft => app.say("The disk is full: nothing was written.", .{}),
        error.OutOfMemory => e,
        else => app.say("The project couldn't be written ({t}): nothing was left behind.", .{e}),
    };
    app.openProject(app.gpa, io, path, null) catch |e| return app.say("The project was written but doesn't open ({t}).", .{e});
    app.new_open = false;
}

/// A folder the folder dialog chose, into the form.
fn tookFolder(app: *App, f: *zui.Ui.Frame) !void {
    const id = app.new_choosing orelse return;
    for (f.chosen) |c| if (c.id == id) {
        app.new_choosing = null;
        if (c.result == .chosen and c.paths.len > 0) try app.tookParent(c.paths[0]);
    };
}

/// Where new projects go: the settings' `projects.root`, else
/// `$HOME/ZuiStudioProjects`; null with neither. `buf` holds it.
fn projectsRoot(app: *const App, buf: []u8) ?[]const u8 {
    if (app.settings) |st| if (st.getString(setting_projects_root)) |r| if (r.len > 0) return r;
    const home = app.home orelse return null;
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/ZuiStudioProjects", .{std.mem.trimEnd(u8, home, "/")}) catch null;
}

/// The folder dialog's options: opened in the parent picked, else the root.
pub fn chooserOptions(app: *App) zui.Ui.FileChooser {
    const at: []const u8 = if (app.new_parent.items.len > 0) app.new_parent.items else app.projectsRoot(&app.root_buf) orelse "";
    return .{ .title = "A Folder for the Project", .accept_label = "_Choose", .current_folder = at };
}

/// A folder picked in the dialog: the parent, the name's folder in it,
/// still following the name.
pub fn tookParent(app: *App, parent: []const u8) !void {
    try set(app.gpa, &app.new_parent, parent);
    try app.followName();
}

/// The Folder field as the name gives it: `<parent or root>/<folder
/// name>`; empty with no name or no root.
fn followName(app: *App) !void {
    const v = &app.new_form.values;
    var nb: [starter.max_folder_name]u8 = undefined;
    const leaf = starter.folderName(&nb, v.name.items);
    var rb: [std.fs.max_path_bytes]u8 = undefined;
    const base: ?[]const u8 = if (app.new_parent.items.len > 0) app.new_parent.items else app.projectsRoot(&rb);
    v.folder.clearRetainingCapacity();
    if (leaf.len > 0) if (base) |b| try v.folder.print(app.new_form.gpa, "{s}/{s}", .{ std.mem.trimEnd(u8, b, "/"), leaf });
    try set(app.gpa, &app.new_auto_folder, v.folder.items);
}

/// The root made (0700, as the studio's other folders) when the folder
/// for a new project is in it.
fn makeRoot(app: *const App, io: std.Io, folder: []const u8) void {
    var rb: [std.fs.max_path_bytes]u8 = undefined;
    const root = app.projectsRoot(&rb) orelse return;
    const r = std.mem.trimEnd(u8, root, "/");
    if (!std.mem.startsWith(u8, folder, r) or folder.len <= r.len or folder[r.len] != '/') return;
    if (std.fs.path.dirname(r)) |parent| std.Io.Dir.cwd().createDirPath(io, parent) catch {};
    std.Io.Dir.cwd().createDir(io, r, .fromMode(0o700)) catch |e| if (e != error.PathAlreadyExists) log.info("{s} not made: {t}", .{ r, e });
}

/// Opens the project in folder `path` (closing the one open), the
/// studio as its state left it: the panels' layout, the shown screen's
/// zoom and scroll, the selection. Values a state file holds out of range
/// are brought within it (a layout that doesn't parse: the studio's own).
pub fn openProject(app: *App, gpa: std.mem.Allocator, io: std.Io, path: []const u8, problem: ?*Manifest.Problem) !void {
    // The one open saved first, so opening it again reads what's shown now.
    if (app.project) |*cur| {
        app.keep(cur) catch |e| log.warn("the studio's state for the project not kept: {t}", .{e});
        cur.save() catch |e| log.warn("the studio's state for the project not saved: {t}", .{e});
    }
    var p = try Project.open(gpa, io, path, problem);
    errdefer p.close();
    const v = try p.shownView();
    app.closeProject();
    app.zoom = if (std.math.isNan(v.zoom)) 1 else std.math.clamp(v.zoom, min_zoom, max_zoom);
    app.pan = .{ finiteOr(v.pan_x, 48), finiteOr(v.pan_y, 48) };
    app.layout = initial_layout;
    if (p.state.value.layout.items.len > 0) app.layout = withEveryPanel(w.DockLayout.parse(p.state.value.layout.items, &panels) catch initial_layout);
    // The design as saved; none yet, the one shown stays.
    // No design yet: the studio's own, never the last project's canvas.
    app.doc = if (p.design_found) .fromStored(&p.design.value) else .sample();
    // Undo is of this design's edits only.
    app.history.clear();
    app.doc_hash = null;
    const sel = p.state.value.selected;
    app.doc.select(if (sel) |k| (if (k < app.doc.len) @intCast(k) else null) else null);
    try set(gpa, &app.pref_zig_project, p.manifest.zig orelse "");
    app.project = p;
    app.zig_owed = true;
    app.zig_ask = false;
    app.zig_declined = false;
}

fn finiteOr(v: f32, default: f32) f32 {
    return if (std.math.isFinite(v) and @abs(v) <= 1e6) v else default;
}

/// Closes the project open, if any, keeping the studio's state for it.
pub fn closeProject(app: *App) void {
    const p = if (app.project) |*p| p else return;
    app.keep(p) catch |e| log.warn("the studio's state for the project not kept: {t}", .{e});
    // What it built or runs ends with it (a fetch's build.zig.zon put back).
    app.stopJob();
    app.fetchStopped(true);
    // Not put back even now: never written into another project.
    if (app.pkg_stopping) {
        log.warn("build.zig.zon of {s} not put back after a stopped fetch", .{p.path});
        app.pkg_stopping = false;
        app.pkg_restore_failed = false;
        if (app.pkg_before) |before| app.gpa.free(before);
        app.pkg_before = null;
        app.pkg_adding.clearRetainingCapacity();
    }
    app.job = null;
    app.history.clear();
    // Autosave's pending save made now.
    if (app.save_due_ms != null) _ = app.saveNow();
    app.save_due_ms = null;
    app.unsaved = false;
    app.save_bar = false;
    app.doc_hash = null;
    p.close();
    app.project = null;
    app.pref_zig_project.clearRetainingCapacity();
    app.zig_owed = true;
    app.zig_ask = false;
    app.zig_declined = false;
}

/// The studio as it is, into `p`'s state.
fn keep(app: *const App, p: *Project) !void {
    var buf: [4096]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buf);
    try app.layout.write(&panels, &out);
    try p.setLayout(out.buffered());
    const v = try p.shownView();
    v.zoom = app.zoom;
    v.pan_x = app.pan[0];
    v.pan_y = app.pan[1];
    p.state.value.selected = if (app.doc.selected) |k| k else null;
    // Saved as it closes (the clock is the state's own: due at once).
    p.state.changed(0);
}

/// Draws a frame of the window.
pub fn build(app: *App, f: *zui.Ui.Frame) !void {
    if (app.paste_wanted) for (f.events) |e| if (e == .paste) {
        try app.pasteNow(f);
        break;
    };
    app.keepDesign(f);
    f.title = if (app.unsaved and app.save_due_ms == null) "• zui Studio" else "zui Studio";
    if (f.close_requested) {
        // Autosave's pending save first; what's still unsaved (autosave
        // off, a save that failed) asked about.
        if (app.settle()) app.closeNow(f) else {
            app.close_then = .window;
            app.close_ask = true;
        }
    }
    try app.tookFolder(f);
    try app.lookForZig(f);
    app.pollJob(f);
    try zui.builder.render(f, app, screen);
}

fn screen(app: *const App, ui: *Ui) void {
    const f = ui.f;
    const acts = actions(app, f) catch return;
    ui.actions(acts);
    const row_h: zui.layout.Size = .fixed(w.controlHeight(f) / f.scale);
    var tools: [6]w.ToolbarItem = undefined;
    for (acts[9..15], &tools) |*a, *t| t.* = .{ .action = a };
    _ = ui.root().mount(.{
        ui.menuBar(&.{
            .{ .label = "File", .items = &.{ .{ .action = &acts[15] }, .{ .action = &acts[0] }, .{ .action = &acts[1] }, .{ .action = &acts[2] } } },
            .{ .label = "Edit", .items = &.{ .{ .action = &acts[3] }, .{ .action = &acts[4] }, .{ .label = "", .separator = true }, .{ .action = &acts[22] }, .{ .action = &acts[23] }, .{ .action = &acts[24] }, .{ .action = &acts[21] }, .{ .action = &acts[20] }, .{ .label = "", .separator = true }, .{ .action = &acts[16] } } },
            .{ .label = "View", .items = &.{ .{ .action = &acts[5] }, .{ .action = &acts[6] }, .{ .action = &acts[7] } } },
            .{ .label = "Project", .items = &.{.{ .action = &acts[25] }} },
            .{ .label = "Run", .items = &.{ .{ .action = &acts[17] }, .{ .action = &acts[18] }, .{ .action = &acts[19] } } },
            .{ .label = "Help", .items = &.{.{ .action = &acts[8] }} },
        }).set(.label, "Menu").set(.width, .grow).set(.height, row_h),
        ui.toolbar(&tools).set(.label, "Tools").set(.width, .grow).set(.height, row_h),
        ui.infoBar(saveWords(app, ui), .save_bar).set(.severity, .@"error").set(.width, .grow),
        ui.dockLayout(.layout, &panels, panel).set(.width, .grow).set(.height, .grow),
        ui.custom(@constCast(app), status).set(.width, .grow).set(.height, .fixed(@round(f.theme.text_sizes.caption * 2))),
        ui.aboutDialog(.{
            .name = "zui Studio",
            .version = "0.0.0",
            .developer = "Felix Orinda",
            .copyright = "© 2026 Felix Orinda",
            .license = "MIT",
            .release_notes = "The first frame: docked panels, a canvas, layers and properties.",
        }, .about_open),
        newProjectDialog(app, ui),
        ui.preferencesDialog(&pref_pages, .prefs_open, .prefs).mount(.{ zigPage(app, ui), editingPage(ui) }),
        zigAskDialog(app, ui),
        packagesDialog(app, ui),
        ui.dialog("Save Changes?", .close_ask).set(.width, .fixed(420)).on(.close, .{ .action = "close_cancel" }).mount(.{
            ui.column().set(.padding, .all(.lg)).set(.gap, .md).set(.width, .grow).mount(.{
                ui.label(if (app.close_then == .new_project) "The design has changes that aren't saved. Save them before the new project opens?" else "The design has changes that aren't saved. Save them before closing?").set(.wrap, true).set(.width, .grow),
                ui.row().set(.gap, .sm).set(.width, .grow).set(.main_align, .end).mount(.{
                    ui.button("Don't Save").on(.click, .{ .action = "close_discard" }),
                    ui.button("Cancel").on(.click, .{ .action = "close_cancel" }),
                    ui.button("Save").on(.click, .{ .action = "close_save" }),
                }),
            }),
        }),
        ui.dialog("Stop the Running Build?", .build_ask).set(.width, .fixed(400)).on(.close, .{ .action = "build_cancel" }).mount(.{
            ui.column().set(.padding, .all(.lg)).set(.gap, .md).set(.width, .grow).mount(.{
                ui.label("A build or run is still going. Stop it and start again?").set(.wrap, true).set(.width, .grow),
                ui.row().set(.gap, .sm).set(.width, .grow).set(.main_align, .end).mount(.{
                    ui.button("Cancel").on(.click, .{ .action = "build_cancel" }),
                    ui.button("Stop and Start Again").on(.click, .{ .action = "build_restart" }),
                }),
            }),
        }),
    });
}

const pref_pages = [_]w.PreferencesPage{
    .{ .name = "zig", .title = "Zig", .rows = &.{
        .{ .title = "Zig", .subtitle = "The toolchain projects are built with" },
        .{ .title = "Zig for All Projects" },
        .{ .title = "Zig for This Project" },
        .{ .title = "ZLS" },
        .{ .title = "Apply" },
    } },
    .{ .name = "editing", .title = "Editing", .rows = &.{
        .{ .title = "Save Automatically", .subtitle = "Edits saved a moment after they stop" },
    } },
};

/// Use This Project's Zig?: a cloned project's manifest may name any
/// program; it runs only once the person says so.
fn zigAskDialog(app: *const App, ui: *Ui) Ui.Node {
    const value = if (app.project) |p| p.manifest.zig orelse "" else "";
    const text = ui.fmt("This project asks to be built with “{s}”. Allow it only if you trust the project: zui Studio runs that program. Until then it uses the Zig for all projects.", .{value});
    return ui.dialog("Use This Project's Zig?", .zig_ask).set(.width, .fixed(440)).on(.close, .{ .action = "pref_deny_zig" }).mount(.{
        ui.column().set(.padding, .all(.lg)).set(.gap, .md).set(.width, .grow).mount(.{
            ui.label(text).set(.wrap, true).set(.width, .grow),
            ui.row().set(.gap, .sm).set(.width, .grow).set(.main_align, .end).mount(.{
                ui.button("Don't Allow").on(.click, .{ .action = "pref_deny_zig" }),
                ui.button("Allow").on(.click, .{ .action = "pref_allow_zig" }),
            }),
        }),
    }).node();
}

/// Preferences › Zig: the Zig found and its version, the paths chosen.
/// Preferences › Editing.
fn editingPage(ui: *Ui) Ui.Node {
    return ui.preferencesGroup("Saving").mount(.{
        ui.switchRow("Save Automatically", .pref_autosave).set(.subtitle, "Edits saved a moment after they stop").on(.change, .{ .action = "pref_autosave" }),
    }).node();
}

fn zigPage(app: *const App, ui: *Ui) Ui.Node {
    const words = zigWords(app, ui.f);
    const project = if (app.project) |p|
        ui.entryRow("Zig for This Project", .pref_zig_project).set(.subtitle, projectZigWords(app, ui, p)).node()
    else
        ui.actionRow("Zig for This Project").set(.subtitle, "Open a project to choose its own").node();
    return ui.column().set(.gap, .lg).set(.width, .grow).mount(.{
        ui.preferencesGroup("Toolchain").set(.width, .grow).mount(.{
            ui.actionRow("Zig").set(.subtitle, words),
            ui.entryRow("Zig for All Projects", .pref_zig).set(.subtitle, "A path; empty: the one found"),
            project,
            ui.entryRow("ZLS", .pref_zls).set(.subtitle, "The language server's path, for editors"),
            ui.buttonRow("Apply").on(.click, .{ .action = "pref_apply" }),
        }),
    }).node();
}

/// File › New Project: a name, an id from it (editable), a folder.
fn newProjectDialog(app: *const App, ui: *Ui) Ui.Node {
    const note = if (app.new_note.items.len > 0) ui.label(app.new_note.items).set(.wrap, true).set(.width, .grow).node() else ui.column().node();
    return ui.dialog("New Project", .new_open).set(.width, .fixed(440)).on(.close, .{ .action = "new_cancel" }).mount(.{
        ui.column().set(.padding, .all(.lg)).set(.gap, .md).set(.width, .grow).mount(.{
            ui.formField(.new_form, "name", .{}, "Name").set(.width, .grow).on(.change, .{ .action = "new_name" }),
            ui.formField(.new_form, "id", .{}, "App ID").set(.hint, "Reverse DNS, as org.example.notes").set(.width, .grow),
            ui.row().set(.gap, .sm).set(.width, .grow).set(.cross_align, .end).mount(.{
                ui.formField(.new_form, "folder", .{}, "Folder").set(.width, .grow),
                ui.button("Choose…").on(.click, .{ .action = "new_choose" }),
            }),
            note,
            ui.row().set(.gap, .sm).set(.width, .grow).set(.main_align, .end).mount(.{
                ui.button("Cancel").on(.click, .{ .action = "new_cancel" }),
                ui.button("Create").set(.variant, .filled).on(.click, .{ .action = "new_create" }),
            }),
        }),
    }).node();
}

/// Panel `i` of `panels`.
fn panel(app: *const App, ui: *Ui, i: usize) Ui.Node {
    const a = @constCast(app);
    return switch (i) {
        0 => ui.custom(a, layersPanel).set(.height, .grow).node(),
        2 => ui.custom(a, canvas.draw).set(.height, .grow).node(),
        3 => ui.custom(a, propertiesPanel).set(.height, .grow).node(),
        build_panel => buildPanel(app, ui),
        else => ui.label("No assets yet.").set(.role, .caption).node(),
    };
}

/// Project › Packages: what the project imports, each removable; a name
/// and a URL to add one with `zig fetch`.
fn packagesDialog(app: *const App, ui: *Ui) Ui.Node {
    const list = ui.column().set(.gap, .xs).set(.width, .grow);
    if (app.project) |p| {
        if (p.manifest.packages.len == 0) _ = list.mount(.{ui.label("No packages yet.")});
        for (p.manifest.packages) |q| _ = list.mount(.{ui.row().set(.gap, .sm).set(.width, .grow).set(.cross_align, .center).mount(.{
            ui.label(q.dep).set(.width, .grow),
            ui.button(ui.fmt("Remove {s}", .{q.dep})).set(.disabled, app.pkgBusy()).on(.click, .{ .action = ui.fmt("pkg_remove_{s}", .{q.dep}) }),
        })});
    }
    const why = whyNoAdd(app);
    return ui.dialog("Packages", .pkg_open).set(.width, .fixed(520)).mount(.{
        ui.column().set(.padding, .all(.lg)).set(.gap, .md).set(.width, .grow).mount(.{
            list,
            ui.textField("Name", .pkg_name).set(.width, .grow),
            ui.textField("URL", .pkg_url).set(.placeholder, "https://… or git+https://…#tag").set(.width, .grow),
            ui.row().set(.gap, .sm).set(.width, .grow).set(.cross_align, .center).mount(.{
                ui.label(app.pkg_status.items).set(.wrap, true).set(.width, .grow),
                ui.button("Add").set(.disabled, why.len > 0).set(.tooltip, why).on(.click, .{ .action = "pkg_add" }),
            }),
        }),
    }).node();
}

/// The Build panel: Build, Run and Stop, how it stands, Zig's errors as
/// links, the output as it came.
fn buildPanel(app: *const App, ui: *Ui) Ui.Node {
    const can = app.canBuild();
    const why = if (app.project == null) "Open a project to build it" else if (can) "" else "Choose a Zig 0.17 in Preferences › Zig";
    var says: []const u8 = if (app.project == null) "No project open." else if (!can) "No Zig 0.17: choose one in Preferences › Zig." else "";
    if (app.job) |*j| {
        var out: std.Io.Writer.Allocating = .init(ui.f.arena);
        j.say(&out.writer) catch {};
        says = out.written();
    }
    var buf: [build_run.max_diagnostics]build_run.Diag = undefined;
    const ds = build_run.diagnostics(app.build_output.items, &buf);
    const errs = ui.column().set(.gap, .xs).set(.width, .grow);
    for (ds, 0..) |d, k|
        _ = errs.mount(.{ui.button(ui.fmt("{s}:{d}:{d}: {s}", .{ d.path, d.line, d.col, d.message })).set(.variant, .flat).on(.click, .{ .action = ui.fmt("build_open_{d}", .{k}) })});
    return ui.column().set(.padding, .all(.sm)).set(.gap, .sm).set(.width, .grow).set(.height, .grow).mount(.{
        ui.row().set(.gap, .sm).set(.width, .grow).set(.cross_align, .center).mount(.{
            ui.button("Build").set(.disabled, !can).set(.tooltip, why).on(.click, .{ .action = "build" }),
            ui.button("Run").set(.disabled, !can).set(.tooltip, why).on(.click, .{ .action = "run" }),
            ui.button("Stop").set(.disabled, !app.building()).on(.click, .{ .action = "stop" }),
            ui.label(says).set(.width, .grow),
        }),
        errs,
        ui.textArea("Build Output", .build_output, null).set(.read_only, true).set(.width, .grow).set(.height, .grow),
    }).node();
}

/// The document's nodes as a tree, the selection the canvas's.
fn layersPanel(app: *App, f: *zui.Ui.Frame, rect: Rect) !void {
    var buf: [Document.max_nodes]u16 = undefined;
    const rows = app.doc.layers(&buf);
    var sel: usize = 0;
    if (app.doc.selected) |s| for (rows, 0..) |r, k| if (r == s) {
        sel = k;
    };
    var l = try w.beginList(f, @src(), rect, rows.len, &sel, .{ .label = "Layers", .tree = true, .none_selected = app.doc.selected == null });
    while (try l.next()) |row| {
        const k = rows[row.index];
        const content = try row.disclosure(app.doc.depth(k), .leaf);
        try w.label(f, content, app.doc.nodes[k].name(), .{});
    }
    const res = try l.end();
    if (res.changed or res.pressed != null) app.doc.select(rows[sel]);
}

/// The selection's place, size and fill.
fn propertiesPanel(app: *App, f: *zui.Ui.Frame, rect: Rect) !void {
    const s = f.scale;
    const pad = @round(f.theme.spacing.md * s);
    const h = w.controlHeight(f);
    const gap = @round(f.theme.spacing.sm * s);
    const label_w = @round(24 * s);
    const sel = app.doc.selected orelse {
        try w.label(f, .{ .x = rect.x + pad, .y = rect.y + pad, .w = rect.w - 2 * pad, .h = h }, "Nothing selected", .{ .role = .caption });
        return;
    };
    const node = &app.doc.nodes[sel];
    var y = rect.y + pad;
    try w.label(f, .{ .x = rect.x + pad, .y = y, .w = rect.w - 2 * pad, .h = h }, node.name(), .{ .role = .heading });
    y += h + gap;
    const fields = [_]struct { name: []const u8, v: *f32, min: f64 }{
        .{ .name = "X", .v = &node.rect.x, .min = -1e5 },
        .{ .name = "Y", .v = &node.rect.y, .min = -1e5 },
        .{ .name = "W", .v = &node.rect.w, .min = 1 },
        .{ .name = "H", .v = &node.rect.h, .min = 1 },
    };
    for (fields, 0..) |fd, k| {
        try w.label(f, .{ .x = rect.x + pad, .y = y, .w = label_w, .h = h }, fd.name, .{});
        var v: f64 = fd.v.*;
        const field: Rect = .{ .x = rect.x + pad + label_w + gap, .y = y, .w = @max(0, rect.w - 2 * pad - label_w - gap), .h = h };
        if (try w.numberField(f, @src(), field, &v, .{ .key = k, .label = fd.name, .min = fd.min, .max = 1e5 })) {
            const new: f32 = @floatCast(v);
            // X and Y move what's inside a frame with it.
            switch (k) {
                0 => app.doc.move(sel, new - fd.v.*, 0),
                1 => app.doc.move(sel, 0, new - fd.v.*),
                else => fd.v.* = new,
            }
        }
        y += h + gap;
    }
    try w.label(f, .{ .x = rect.x + pad, .y = y, .w = rect.w - 2 * pad, .h = h }, "Fill", .{});
    y += h + gap;
    _ = try w.colorButton(f, @src(), .{ .x = rect.x + pad, .y = y, .w = @max(0, rect.w - 2 * pad), .h = h }, &node.fill, .{ .label = "Fill" });
}

/// The status bar: the zoom and what's selected.
fn status(app: *App, f: *zui.Ui.Frame, r: Rect) !void {
    const zoom = try std.fmt.allocPrint(f.arena, "{d:.0}%", .{app.zoom * 100});
    const sel = if (app.doc.selected) |s| app.doc.nodes[s].name() else "Nothing selected";
    try w.statusBar(f, r, &.{sel}, &.{zoom});
}
