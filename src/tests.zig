//! zui Studio driven headless: each step a run of a `zui.headless.Window`
//! with input queued, the app's state and the semantic tree checked
//! after (`zui.testing` finders), the first frame audited for
//! accessibility, the window matched against its golden.

const std = @import("std");
const zui = @import("zui");
const Document = @import("Document.zig");
const App = @import("App.zig");
const Project = @import("project/Project.zig");
const starter = @import("project/starter.zig");
const toolchain = @import("project/toolchain.zig");

const testing = std.testing;
const gpa = testing.allocator;
const width = 1280;
const height = 800;

/// A Ui and the app it runs.
const Studio = struct {
    ui: zui.Ui,
    app: App,
    win: ?zui.headless.Window = null,

    fn init() Studio {
        var ui = zui.Ui.init(gpa);
        ui.confirm_close = true;
        var app = App.init(gpa) catch @panic("out of memory");
        // No system folder looked in: a Zig installed there changes nothing.
        app.places = .{ .root = "/dev/null/none" };
        return .{ .ui = ui, .app = app };
    }

    fn deinit(s: *Studio) void {
        s.app.deinit();
        if (s.win) |*w| w.close();
        s.ui.deinit();
    }

    /// A fresh window to queue input on before `run`.
    fn window(s: *Studio) !*zui.headless.Window {
        if (s.win) |*w| w.close();
        s.win = try .open(gpa, width, height, 1);
        return &s.win.?;
    }

    /// Builds frames until nothing more is due.
    fn run(s: *Studio) !void {
        if (s.win == null) _ = try s.window();
        try s.ui.run(testing.io, &s.win.?, &s.app, App.build);
    }

    fn find(s: *Studio, q: zui.testing.Query) !zui.semantics.Node {
        return zui.testing.Finder.of(&s.ui).one(q);
    }
};

fn centre(n: zui.semantics.Node) [2]f32 {
    return .{ n.bounds.x + n.bounds.w / 2, n.bounds.y + n.bounds.h / 2 };
}

/// A left drag from `a` to `b`, window pixels.
fn drag(w: *zui.headless.Window, a: [2]f32, b: [2]f32) void {
    w.inject(.{ .pointer_motion = .{ .x = a[0], .y = a[1] } });
    w.inject(.{ .pointer_button = .{ .button = .left, .pressed = true, .x = a[0], .y = a[1] } });
    w.inject(.{ .pointer_motion = .{ .x = (a[0] + b[0]) / 2, .y = (a[1] + b[1]) / 2 } });
    w.inject(.{ .pointer_motion = .{ .x = b[0], .y = b[1] } });
    w.inject(.{ .pointer_button = .{ .button = .left, .pressed = false, .x = b[0], .y = b[1] } });
}

/// Where document point `p` is drawn on the canvas, window pixels.
fn onCanvas(s: *Studio, p: [2]f32) ![2]f32 {
    const c = try s.find(.{ .role = .image, .label = "Canvas" });
    return .{ c.bounds.x + s.app.pan[0] + p[0] * s.app.zoom, c.bounds.y + s.app.pan[1] + p[1] * s.app.zoom };
}

test "the window: menus, tools, the docked panels and a status bar, accessible" {
    var s: Studio = .init();
    defer s.deinit();
    try s.run();
    _ = try s.find(.{ .role = .menubar });
    _ = try s.find(.{ .role = .toolbar, .label = "Tools" });
    _ = try s.find(.{ .role = .tab_panel, .label = "Layers" });
    _ = try s.find(.{ .role = .tab, .label = "Assets" });
    _ = try s.find(.{ .role = .tab_panel, .label = "Canvas" });
    _ = try s.find(.{ .role = .tab_panel, .label = "Properties" });
    _ = try s.find(.{ .role = .image, .label = "Canvas" });
    _ = try s.find(.{ .role = .tree, .label = "Layers" });
    _ = try s.find(.{ .role = .status, .label = "Nothing selected  100%" });
    var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
    defer audit.deinit();
    try audit.expectAccessible(.{});
}

test "the window as drawn, dark" {
    var s: Studio = .init();
    defer s.deinit();
    s.app.doc.select(1);
    try s.run();
    try zui.testing.golden.expectMatchesFile(s.win.?.bitmap(), "testdata/studio.png");
}

test "a layer clicked is selected: outlined on the canvas, its place in Properties" {
    var s: Studio = .init();
    defer s.deinit();
    try s.run();
    const row = try s.find(.{ .role = .label, .label = "Rectangle 1" });
    zui.testing.click(try s.window(), row);
    try s.run();
    try testing.expectEqual(1, s.app.doc.selected);
    const x = try s.find(.{ .role = .spinbutton, .label = "X" });
    try testing.expectEqualStrings("40", x.value);
    _ = try s.find(.{ .role = .status, .label = "Rectangle 1  100%" });
}

test "X stepped up in Properties moves the shape" {
    var s: Studio = .init();
    defer s.deinit();
    s.app.doc.select(1);
    try s.run();
    const x = try s.find(.{ .role = .spinbutton, .label = "X" });
    const w = try s.window();
    zui.testing.click(w, x);
    zui.testing.press(w, .up, .{});
    try s.run();
    try testing.expectEqual(41, s.app.doc.nodes[1].rect.x);
}

test "the Move tool drags a shape on the canvas; a click on the ground selects nothing" {
    var s: Studio = .init();
    defer s.deinit();
    try s.run();
    const from = try onCanvas(&s, .{ 120, 90 });
    drag(try s.window(), from, .{ from[0] + 50, from[1] + 30 });
    try s.run();
    try testing.expectEqual(1, s.app.doc.selected);
    try testing.expectEqual(90, s.app.doc.nodes[1].rect.x);
    try testing.expectEqual(70, s.app.doc.nodes[1].rect.y);
    const ground = try onCanvas(&s, .{ 700, 200 });
    drag(try s.window(), ground, ground);
    try s.run();
    try testing.expectEqual(null, s.app.doc.selected);
}

test "the Rectangle tool draws a rectangle in the frame, then hands back to Move" {
    var s: Studio = .init();
    defer s.deinit();
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .label = "Rectangle", .role = .toggle_button }));
    try s.run();
    try testing.expectEqual(.rectangle, s.app.tool);
    const before = s.app.doc.len;
    const a = try onCanvas(&s, .{ 200, 160 });
    drag(try s.window(), a, .{ a[0] + 60, a[1] + 40 });
    try s.run();
    try testing.expectEqual(before + 1, s.app.doc.len);
    const n = s.app.doc.nodes[before];
    try testing.expectEqual(.rectangle, n.kind);
    try testing.expectEqual(0, n.parent);
    try testing.expectEqual(200, n.rect.x);
    try testing.expectEqual(60, n.rect.w);
    try testing.expectEqual(40, n.rect.h);
    try testing.expectEqual(before, s.app.doc.selected);
    try testing.expectEqual(.move, s.app.tool);
    _ = try s.find(.{ .role = .status, .label = "Rectangle 2  100%" });
}

test "a layout kept before the Build panel was there gets it under the canvas" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try Project.testProject(&t, &buf);
    {
        var s: Studio = .init();
        defer s.deinit();
        try s.app.openProject(gpa, testing.io, path, null);
        try s.run();
        s.app.layout = try zui.widgets.DockLayout.parse("(row 1 (stack 0 properties) 4 (stack 0 canvas) 1 (stack 0 layers assets))", &App.panels);
        s.app.closeProject();
    }
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, path, null);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try s.app.layout.write(&App.panels, &out.writer);
    try testing.expectEqualStrings("(row 1 (stack 0 properties) 4 (column 1 (stack 0 canvas) 1 (stack 0 build)) 1 (stack 0 layers assets))", out.written());
}

test "a project closed and opened again comes back as it was: layout, zoom, scroll, selection" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try Project.testProject(&t, &buf);
    const moved = "(row 1 (stack 0 properties build) 4 (stack 0 canvas) 1 (stack 0 layers assets))";
    {
        var s: Studio = .init();
        defer s.deinit();
        try s.app.openProject(gpa, testing.io, path, null);
        try s.run();
        // A layer picked, zoomed in, panned, the panels moved.
        zui.testing.click(try s.window(), try s.find(.{ .role = .label, .label = "Rectangle 1" }));
        try s.run();
        zui.testing.press(try s.window(), .equal, .{ .ctrl = true });
        try s.run();
        s.app.pan = .{ 12, 34 };
        s.app.layout = try zui.widgets.DockLayout.parse(moved, &App.panels);
        s.app.closeProject();
        try testing.expect(s.app.project == null);
    }
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, path, null);
    try s.run();
    _ = try s.find(.{ .role = .status, .label = "Rectangle 1  125%" });
    try testing.expectEqual([2]f32{ 12, 34 }, s.app.pan);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try s.app.layout.write(&App.panels, &out.writer);
    try testing.expectEqualStrings(moved, out.written());
}

test "the project open, opened again, keeps what the studio shows now" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try Project.testProject(&t, &buf);
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, path, null);
    s.app.zoom = 2;
    s.app.pan = .{ 7, 8 };
    try s.app.openProject(gpa, testing.io, path, null);
    try testing.expectEqual(2, s.app.zoom);
    try testing.expectEqual([2]f32{ 7, 8 }, s.app.pan);
}

test "the project opened again after .zui-studio became a link writes nothing through it" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try Project.testProject(&t, &buf);
    try t.dir.createDirPath(testing.io, "elsewhere");
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, path, null);
    s.app.zoom = 2;
    try t.dir.symLink(testing.io, "elsewhere", Project.state_dir, .{ .is_directory = true });
    try s.app.openProject(gpa, testing.io, path, null);
    var d = try t.dir.openDir(testing.io, "elsewhere", .{ .iterate = true });
    defer d.close(testing.io);
    var it = d.iterate();
    try testing.expectEqual(null, try it.next(testing.io));
}

test "a project's state with values out of range opens at the defaults' bounds" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try Project.testProject(&t, &buf);
    try t.dir.createDirPath(testing.io, Project.state_dir);
    try t.dir.writeFile(testing.io, .{
        .sub_path = Project.state_dir ++ "/" ++ Project.state_file,
        .data = "{\"version\": 1, \"value\": {\"layout\": \"(nonsense\", \"open\": [{\"screen\": \"screens/main.zon\", \"zoom\": 1e9, \"pan_x\": \"nan\", \"pan_y\": 5}], \"shown\": 7, \"selected\": 9999}}",
    });
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, path, null);
    try s.run();
    try testing.expectEqual(App.max_zoom, s.app.zoom);
    try testing.expectEqual([2]f32{ 48, 5 }, s.app.pan);
    try testing.expectEqual(null, s.app.doc.selected);
    _ = try s.find(.{ .role = .tab_panel, .label = "Layers" });
}

/// File › New Project, its dialog shown.
fn openNewProject(s: *Studio) !void {
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .menuitem, .label = "File" }));
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .menuitem, .label = "New Project…" }));
    try s.run();
    _ = try s.find(.{ .role = .dialog, .label = "New Project" });
}

/// Types `text` into the field labelled `label`.
fn typeInto(s: *Studio, label: []const u8, text: []const u8) !void {
    const w = try s.window();
    zui.testing.click(w, try s.find(.{ .role = .text_input, .label = label }));
    zui.testing.typeText(w, text);
    try s.run();
}

test "New Project: the id follows the name until edited, a bad id said in words, accessible" {
    var s: Studio = .init();
    defer s.deinit();
    s.ui.reduced_motion = true;
    try openNewProject(&s);
    try typeInto(&s, "Name", "My Notes");
    try testing.expectEqualStrings("org.example.mynotes", (try s.find(.{ .role = .text_input, .label = "App ID" })).value);
    var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
    defer audit.deinit();
    try audit.expectAccessible(.{});
    // Edited, the id no longer follows; a bad one refused on Create.
    const w = try s.window();
    zui.testing.click(w, try s.find(.{ .role = .text_input, .label = "App ID" }));
    zui.testing.press(w, .a, .{ .ctrl = true });
    zui.testing.typeText(w, "notes");
    try s.run();
    try typeInto(&s, "Name", " Two");
    try testing.expectEqualStrings("notes", (try s.find(.{ .role = .text_input, .label = "App ID" })).value);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    _ = try s.find(.{ .role = .alert, .label_contains = "reverse DNS" });
    _ = try s.find(.{ .role = .alert, .label_contains = "Choose a folder" });
    try testing.expect(s.app.project == null);
}

test "New Project writes the starter and opens it; a folder that isn't empty only once chosen again" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try t.dir.createDirPath(testing.io, "mine");
    try t.dir.writeFile(testing.io, .{ .sub_path = "mine/notes.txt", .data = "mine" });
    var buf: [128]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/mine", .{t.sub_path});

    var s: Studio = .init();
    defer s.deinit();
    s.ui.reduced_motion = true;
    try openNewProject(&s);
    try typeInto(&s, "Name", "Notes");
    try typeInto(&s, "Folder", folder);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    _ = try s.find(.{ .role = .label, .label_contains = "isn't empty" });
    try testing.expect(s.app.project == null);
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, "mine/zui.zon", .{}));
    // Chosen again, knowing so: written beside, opened, the dialog gone.
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    try testing.expect(s.app.project != null);
    try testing.expectEqualStrings("org.example.notes", s.app.project.?.manifest.id);
    try testing.expect(!s.app.new_open);
    var b2: [16]u8 = undefined;
    try testing.expectEqualStrings("mine", try t.dir.readFile(testing.io, "mine/notes.txt", &b2));
    _ = try t.dir.statFile(testing.io, "mine/build/zui_project.zig", .{});
}

test "New Project says which files stayed when what was moved in can't be taken back out" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try t.dir.createDirPath(testing.io, "mine");
    try t.dir.writeFile(testing.io, .{ .sub_path = "mine/notes.txt", .data = "mine" });
    var buf: [128]u8 = undefined;
    const folder = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/mine", .{t.sub_path});
    starter.test_race = true;
    defer starter.test_race = false;
    starter.test_fail_back = true;
    defer starter.test_fail_back = false;

    var s: Studio = .init();
    defer s.deinit();
    s.ui.reduced_motion = true;
    try openNewProject(&s);
    try typeInto(&s, "Name", "Notes");
    try typeInto(&s, "Folder", folder);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    _ = try s.find(.{ .role = .label, .label_contains = "couldn't be taken back out" });
    try testing.expect(s.app.project == null);
}

/// Frames until `done(app)`, a real moment between them (a child
/// process answering).
fn settleUntil(s: *Studio, comptime done: fn (*App) bool) !void {
    for (0..300) |k| {
        // The first run hears what's queued on the window.
        if (k > 0) _ = try s.window();
        try s.run();
        if (done(&s.app)) return;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    }
    return error.TimedOut;
}

fn zigKnown(app: *App) bool {
    return !app.zig.busy();
}

/// Preferences › Zig, shown.
fn openPreferences(s: *Studio) !void {
    try s.run();
    zui.testing.press(try s.window(), .comma, .{ .ctrl = true });
    try s.run();
    _ = try s.find(.{ .role = .dialog, .label = "Preferences" });
}

/// A studio whose settings are in `t`, Zig looked for on `path` only
/// (the system's folders under a root that can't exist: none of them).
fn studioIn(t: *testing.TmpDir, path: []const u8) !Studio {
    var s: Studio = .init();
    var b: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&b, ".zig-cache/tmp/{s}/config", .{t.sub_path});
    try s.app.useSettings(try zui.Settings.load(gpa, testing.io, dir, "settings.conf"));
    s.app.places = .{ .path = path, .root = "/dev/null/none" };
    s.ui.reduced_motion = true;
    return s;
}

test "Preferences › Zig: the Zig found and its version, accessible; a path chosen for all projects wins and is kept" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "bin/zig", "echo 0.17.0");
    try toolchain.fakeZig(&t, "old/zig", "echo 0.16.0");
    var b: [2][128]u8 = undefined;
    const bin = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path});
    var s = try studioIn(&t, bin);
    defer s.deinit();
    try openPreferences(&s);
    try settleUntil(&s, zigKnown);
    _ = try s.find(.{ .label_contains = "Zig 0.17.0 at" });
    var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
    defer audit.deinit();
    // ponytail: zui v0.15.0's preferences dialog itself: its Close after
    // the search in Tab order, its pages list measured against its own
    // selection fill (z-ui gaps, reported); the Zig page's rows pass.
    try audit.expectAccessible(.{ .exempt = &.{ .{ .rule = .focus_order, .label = "Close" }, .{ .rule = .contrast, .label = "Pages" } } });
    // Another path typed for all projects: looked at instead, kept.
    const old = try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/old/zig", .{t.sub_path});
    try typeInto(&s, "Zig for All Projects", old);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Apply" }));
    try settleUntil(&s, zigKnown);
    _ = try s.find(.{ .label_contains = "is Zig 0.16.0; zui needs 0.17." });
    try testing.expect(s.app.zig.usable() == null);
    var again = try zui.Settings.load(gpa, testing.io, s.app.settings.?.dir, "settings.conf");
    defer again.deinit();
    try testing.expectEqualStrings(old, again.getString(App.setting_zig).?);
}

test "a path typed in Preferences runs nothing until applied: the project's then wins, kept in its manifest" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "bin/zig", "echo 0.16.0");
    try toolchain.fakeZig(&t, "mine/zig", "echo 0.17.0");
    // What's typed on the way there would run, were it looked at.
    try toolchain.fakeZig(&t, "mine/zi", "mkdir -p \"$(dirname \"$0\")/../tools\"; touch \"$(dirname \"$0\")/../tools/ran\"; echo 0.17.0");
    try toolchain.fakeZig(&t, "mine/z", "mkdir -p \"$(dirname \"$0\")/../tools\"; touch \"$(dirname \"$0\")/../tools/ran\"; echo 0.17.0");
    var b: [2][128]u8 = undefined;
    const bin = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path});
    var s = try studioIn(&t, bin);
    defer s.deinit();
    defer s.app.closeProject();
    const path = try Project.testProject(&t, &b[1]);
    try s.app.openProject(gpa, testing.io, path, null);
    try openPreferences(&s);
    try settleUntil(&s, zigKnown);
    try testing.expect(s.app.zig.usable() == null);
    try typeInto(&s, "Zig for This Project", "mine/zig");
    try typeInto(&s, "Zig for All Projects", "mine/z");
    try settleUntil(&s, zigKnown);
    try testing.expect(!ran(&t));
    try testing.expect(s.app.zig.usable() == null);
    var zb: [512]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, try t.dir.readFile(testing.io, "zui.zon", &zb), "mine/zig") == null);
    try typeInto(&s, "Zig for All Projects", "ig");
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Apply" }));
    try settleUntil(&s, zigKnown);
    try testing.expect(!ran(&t));
    try testing.expect(std.mem.endsWith(u8, s.app.zig.usable().?, "mine/zig"));
    try testing.expect(std.mem.indexOf(u8, try t.dir.readFile(testing.io, "zui.zon", &zb), "mine/zig") != null);
}

test "no Zig anywhere is said in words" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    try openPreferences(&s);
    try settleUntil(&s, zigKnown);
    _ = try s.find(.{ .label_contains = "No Zig found on PATH" });
}

/// Opens a project in `t`'s folder `sub` ("" its root) with `.zig = zig`.
fn projectAsking(s: *Studio, t: *testing.TmpDir, buf: []u8, sub: []const u8, zig: []const u8) !void {
    var mb: [1024]u8 = undefined;
    const text = try std.fmt.bufPrint(&mb, ".{{ .format = 1, .id = \"org.example.notes\", .name = \"Notes\", .windows = .{{ .main = .{{ .screen = \"screens/main.zon\" }} }}, .zig = \"{s}\" }}\n", .{zig});
    var pb: [256]u8 = undefined;
    if (sub.len > 0) try t.dir.createDirPath(testing.io, sub);
    try t.dir.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&pb, "{s}{s}zui.zon", .{ sub, if (sub.len > 0) "/" else "" }), .data = text });
    const path = try std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}/{s}", .{ t.sub_path, sub });
    try s.app.openProject(gpa, testing.io, path, null);
}

fn ran(t: *testing.TmpDir) bool {
    _ = t.dir.statFile(testing.io, "tools/ran", .{}) catch return false;
    return true;
}

test "a project's own Zig never runs until allowed; one inside the project is asked about each session" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "bin/zig", "echo 0.17.0");
    try toolchain.fakeZig(&t, "tools/zig", "touch \"$(dirname \"$0\")/ran\"; echo 0.17.0");
    var b: [2][128]u8 = undefined;
    const bin = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path});
    {
        var s = try studioIn(&t, bin);
        defer s.deinit();
        defer s.app.closeProject();
        try projectAsking(&s, &t, &b[1], "", "tools/zig");
        try settleUntil(&s, zigKnown);
        _ = try s.find(.{ .role = .dialog, .label = "Use This Project's Zig?" });
        _ = try s.find(.{ .label_contains = "tools/zig" });
        var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
        defer audit.deinit();
        try audit.expectAccessible(.{});
        try testing.expect(!ran(&t));
        try testing.expect(std.mem.endsWith(u8, s.app.zig.usable().?, "bin/zig"));
        zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Don't Allow" }));
        try settleUntil(&s, zigKnown);
        try testing.expect(!ran(&t));
        try testing.expect(std.mem.endsWith(u8, s.app.zig.usable().?, "bin/zig"));
    }
    {
        // Allowed, it runs, its path made whole...
        var s = try studioIn(&t, bin);
        defer s.deinit();
        defer s.app.closeProject();
        try projectAsking(&s, &t, &b[1], "", "tools/zig");
        try settleUntil(&s, zigKnown);
        zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Allow" }));
        try settleUntil(&s, zigKnown);
        try testing.expect(ran(&t));
        const used = s.app.zig.usable().?;
        try testing.expect(std.fs.path.isAbsolute(used) and std.mem.endsWith(u8, used, "tools/zig"));
    }
    try t.dir.deleteFile(testing.io, "tools/ran");
    {
        // ...but inside the project, never kept: asked again.
        var s = try studioIn(&t, bin);
        defer s.deinit();
        defer s.app.closeProject();
        try projectAsking(&s, &t, &b[1], "", "tools/zig");
        try settleUntil(&s, zigKnown);
        try testing.expect(s.app.zig_ask);
        try testing.expect(!ran(&t));
    }
}

test "a project's Zig outside it, allowed, is kept for that program: changed, it is asked about again and not run" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "bin/zig", "echo 0.17.0");
    try toolchain.fakeZig(&t, "tools/zig", "touch \"$(dirname \"$0\")/ran\"; echo 0.17.0");
    var b: [3][128]u8 = undefined;
    const bin = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path});
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const tool = whole[0..try t.dir.realPathFile(testing.io, "tools/zig", &whole)];
    {
        var s = try studioIn(&t, bin);
        defer s.deinit();
        defer s.app.closeProject();
        try projectAsking(&s, &t, &b[1], "proj", tool);
        try settleUntil(&s, zigKnown);
        zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Allow" }));
        try settleUntil(&s, zigKnown);
        try testing.expect(ran(&t));
    }
    try t.dir.deleteFile(testing.io, "tools/ran");
    {
        // Kept: not asked again, run.
        var s = try studioIn(&t, bin);
        defer s.deinit();
        defer s.app.closeProject();
        try projectAsking(&s, &t, &b[1], "proj", tool);
        try settleUntil(&s, zigKnown);
        try testing.expect(!s.app.zig_ask);
        try testing.expect(ran(&t));
    }
    try t.dir.deleteFile(testing.io, "tools/ran");
    // The program changed under the same path: asked again, not run.
    try toolchain.fakeZig(&t, "tools/zig", "touch \"$(dirname \"$0\")/ran\"; echo 0.17.0 # changed");
    {
        var s = try studioIn(&t, bin);
        defer s.deinit();
        defer s.app.closeProject();
        try projectAsking(&s, &t, &b[1], "proj", tool);
        try settleUntil(&s, zigKnown);
        try testing.expect(s.app.zig_ask);
        try testing.expect(!ran(&t));
    }
}

test "a project's Zig named without a path is never looked up on PATH nor run" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "bin/zig", "touch \"$(dirname \"$0\")/../tools/ran\"; echo 0.17.0");
    try t.dir.createDirPath(testing.io, "tools");
    var b: [2][128]u8 = undefined;
    const bin = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path});
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    _ = bin;
    try projectAsking(&s, &t, &b[1], "", "zig");
    try openPreferences(&s);
    try settleUntil(&s, zigKnown);
    try testing.expect(!s.app.zig_ask);
    try testing.expect(!ran(&t));
    _ = try s.find(.{ .label_contains = "isn't a path" });
}

test "a project's Zig that couldn't be saved to its manifest isn't allowed" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "mine/zig", "echo 0.17.0");
    var b: [2][128]u8 = undefined;
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    try t.dir.createDirPath(testing.io, "proj");
    var sub = try t.dir.openDir(testing.io, "proj", .{});
    defer sub.close(testing.io);
    try sub.writeFile(testing.io, .{ .sub_path = "zui.zon", .data = ".{ .format = 1, .id = \"org.example.notes\", .name = \"Notes\", .windows = .{ .main = .{ .screen = \"screens/main.zon\" } } }\n" });
    const path = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/proj", .{t.sub_path});
    try s.app.openProject(gpa, testing.io, path, null);
    try openPreferences(&s);
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const mine = whole[0..try t.dir.realPathFile(testing.io, "mine/zig", &whole)];
    try typeInto(&s, "Zig for This Project", mine);
    // The folder made read-only: the manifest can't be written.
    const z = (try std.fmt.bufPrint(&b[1], "{s}\x00", .{path}))[0..path.len :0];
    _ = std.os.linux.chmod(z, 0o555);
    defer _ = std.os.linux.chmod(z, 0o755);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Apply" }));
    try settleUntil(&s, zigKnown);
    try testing.expect(s.app.zig.usable() == null);
    try testing.expectEqual(0, s.app.zig_session_record.items.len);
}

fn notBuilding(a: *App) bool {
    return if (a.job) |*j| !j.running() else false;
}

fn building(a: *App) bool {
    return if (a.job) |*j| j.running() else false;
}

test "the Build panel: Build in the project's folder, Zig's errors listed, Run asked about while one runs, Stop" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "bin/zig",
        \\if [ "$1" = version ]; then echo 0.17.0; exit 0; fi
        \\pwd > "$(dirname "$0")/ran"; echo "$@" >> "$(dirname "$0")/ran"
        \\if [ "$1" = build ] && [ "$2" = run ]; then echo running; exec sleep 30; fi
        \\echo "src/main.zig:3:5: error: expected ';'" >&2
        \\exit 1
    );
    var b: [2][128]u8 = undefined;
    const bin = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path});
    var s = try studioIn(&t, bin);
    defer s.deinit();
    const path = try Project.testProject(&t, &b[1]);
    // Disabled until a project and a Zig are there, said why.
    try s.run();
    try testing.expect((try s.find(.{ .role = .button, .label = "Build" })).state.disabled);
    try s.app.openProject(gpa, testing.io, path, null);
    try settleUntil(&s, zigKnown);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Build" }));
    try settleUntil(&s, notBuilding);
    var rb: [1024]u8 = undefined;
    const ran_text = try t.dir.readFile(testing.io, "bin/ran", &rb);
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const proj = whole[0..try std.Io.Dir.cwd().realPathFile(testing.io, path, &whole)];
    try testing.expect(std.mem.startsWith(u8, ran_text, proj));
    try testing.expect(std.mem.indexOf(u8, ran_text, "\nbuild") != null);
    // The build file written first.
    _ = try t.dir.statFile(testing.io, "build/zui_project.zig", .{});
    _ = try s.find(.{ .label = "Build failed (exit status 1)." });
    _ = try s.find(.{ .role = .button, .label = "src/main.zig:3:5: expected ';'" });
    var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
    defer audit.deinit();
    try audit.expectAccessible(.{});
    // Run; Run again asks first.
    zui.testing.press(try s.window(), .f5, .{});
    try settleUntil(&s, building);
    zui.testing.press(try s.window(), .f5, .{});
    try s.run();
    _ = try s.find(.{ .role = .dialog, .label = "Stop the Running Build?" });
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Stop and Start Again" }));
    try settleUntil(&s, building);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Stop" }));
    try settleUntil(&s, notBuilding);
    _ = try s.find(.{ .label = "Stopped." });
    // A run ends with the project.
    zui.testing.press(try s.window(), .f5, .{});
    try settleUntil(&s, building);
    const pid = s.app.job.?.pid.?;
    s.app.closeProject();
    try testing.expect(s.app.job == null);
    for (0..100) |_| {
        if (std.os.linux.kill(pid, @fromBackingInt(@intCast(0))) != 0) break;
        // Reaped on a later turn of the loop.
        _ = try s.window();
        try s.run();
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.StillRunning;
}

test "Build checks the allowed Zig again just before it runs: changed, not run, asked about again" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    const body =
        \\if [ "$1" = version ]; then echo 0.17.0; exit 0; fi
        \\touch "$(dirname "$0")/ran"; exit 0
    ;
    try toolchain.fakeZig(&t, "tools/zig", body);
    var b: [2][128]u8 = undefined;
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const tool = whole[0..try t.dir.realPathFile(testing.io, "tools/zig", &whole)];
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    try projectAsking(&s, &t, &b[1], "proj", tool);
    _ = &b[0];
    try settleUntil(&s, zigKnown);
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Allow" }));
    try settleUntil(&s, zigKnown);
    try testing.expect(s.app.zig.usable() != null);
    // Swapped after it was checked.
    try toolchain.fakeZig(&t, "tools/zig", body ++ " # swapped");
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Build" }));
    try s.run();
    try s.run();
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, "tools/ran", .{}));
    try testing.expect(s.app.job == null);
    try testing.expect(std.mem.indexOf(u8, s.app.build_output.items, "changed since it was allowed") != null);
    try settleUntil(&s, zigKnown);
    try testing.expect(s.app.zig_ask);
}

const zon_before =
    \\.{
    \\    .name = .testapp,
    \\    .version = "0.0.0",
    \\    .fingerprint = 0xb172b1a65a17e0d1,
    \\    .minimum_zig_version = "0.17.0",
    \\    .dependencies = .{
    \\        .z_ui = .{ .path = "zui" },
    \\    },
    \\    .paths = .{""},
    \\}
    \\
;

fn fetchDone(a: *App) bool {
    return a.pkg_adding.items.len == 0 and notBuilding(a);
}

/// A project in `t`'s "proj" built by the person's real Zig (from PATH),
/// a package of its own in "greet", one that isn't a Zig package in "plain".
fn packagesProject(t: *testing.TmpDir) !void {
    try t.dir.createDirPath(testing.io, "proj");
    try t.dir.writeFile(testing.io, .{ .sub_path = "proj/zui.zon", .data = Project.manifest_text });
    try t.dir.writeFile(testing.io, .{ .sub_path = "proj/build.zig", .data = "pub fn build(_: *@import(\"std\").Build) void {}\n" });
    try t.dir.writeFile(testing.io, .{ .sub_path = "proj/build.zig.zon", .data = zon_before });
    try t.dir.createDirPath(testing.io, "greet");
    try t.dir.writeFile(testing.io, .{ .sub_path = "greet/build.zig", .data = "const std = @import(\"std\");\npub fn build(b: *std.Build) void {\n    _ = b.addModule(\"greet\", .{ .root_source_file = b.path(\"greet.zig\") });\n}\n" });
    try t.dir.writeFile(testing.io, .{ .sub_path = "greet/build.zig.zon", .data = ".{ .name = .greet, .version = \"0.0.0\", .fingerprint = 0x2df8175b2d9e2ffb, .paths = .{\"\"} }\n" });
    try t.dir.writeFile(testing.io, .{ .sub_path = "greet/greet.zig", .data = "pub const hello = \"Hello\";\n" });
    try t.dir.createDirPath(testing.io, "plain");
    try t.dir.writeFile(testing.io, .{ .sub_path = "plain/a.txt", .data = "x\n" });
}

fn addPackage(s: *Studio, name: []const u8, url: []const u8) !void {
    s.app.pkg_name.clearRetainingCapacity();
    try s.app.pkg_name.appendSlice(gpa, name);
    s.app.pkg_url.clearRetainingCapacity();
    try s.app.pkg_url.appendSlice(gpa, url);
    _ = try s.window();
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Add" }));
    try s.run();
}

test "Project › Packages: a package fetched by Zig is named in both files; one that fails leaves them as they were; removed, both are as before" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try packagesProject(&t);
    const path_env = std.process.Environ.getAlloc(testing.environ, gpa, "PATH") catch return error.SkipZigTest;
    defer gpa.free(path_env);
    var s = try studioIn(&t, path_env);
    defer s.deinit();
    defer s.app.closeProject();
    var b: [3][256]u8 = undefined;
    const path = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/proj", .{t.sub_path});
    try s.app.openProject(gpa, testing.io, path, null);
    try settleUntil(&s, zigKnown);
    if (s.app.zig.usable() == null) return error.SkipZigTest;
    var rb: [2][4096]u8 = undefined;
    const zui_before = try gpa.dupe(u8, try t.dir.readFile(testing.io, "proj/zui.zon", &rb[0]));
    defer gpa.free(zui_before);
    zui.testing.press(try s.window(), .p, .{ .ctrl = true, .shift = true });
    try s.run();
    _ = try s.find(.{ .role = .dialog, .label = "Packages" });
    // Refused before anything runs.
    try addPackage(&s, "my-pkg", "/x");
    try testing.expect(s.app.job == null);
    try testing.expect(std.mem.indexOf(u8, s.app.pkg_status.items, "identifier") != null);
    try addPackage(&s, "z_ui", "/x");
    try testing.expect(s.app.job == null);
    // Fails: no such place; not a Zig package. Both files as they were.
    var whole: [2][std.fs.max_path_bytes]u8 = undefined;
    const greet = whole[0][0..try t.dir.realPathFile(testing.io, "greet", &whole[0])];
    const plain = whole[1][0..try t.dir.realPathFile(testing.io, "plain", &whole[1])];
    try addPackage(&s, "nope", try std.fmt.bufPrint(&b[1], "{s}/missing", .{greet}));
    try settleUntil(&s, fetchDone);
    try testing.expect(std.mem.indexOf(u8, s.app.pkg_status.items, "couldn't be added") != null);
    try testing.expectEqualStrings(zon_before, try t.dir.readFile(testing.io, "proj/build.zig.zon", &rb[1]));
    try addPackage(&s, "plain", plain);
    try settleUntil(&s, fetchDone);
    try testing.expect(std.mem.indexOf(u8, s.app.pkg_status.items, "isn't a Zig package") != null);
    try testing.expectEqualStrings(zon_before, try t.dir.readFile(testing.io, "proj/build.zig.zon", &rb[1]));
    try testing.expectEqualStrings(zui_before, try t.dir.readFile(testing.io, "proj/zui.zon", &rb[0]));
    // Added: in both files and the build file.
    try addPackage(&s, "greet", greet);
    try settleUntil(&s, fetchDone);
    try testing.expect(std.mem.indexOf(u8, try t.dir.readFile(testing.io, "proj/build.zig.zon", &rb[1]), ".greet = .{") != null);
    try testing.expectEqualStrings("greet", s.app.project.?.manifest.packages[0].dep);
    var gb: [16 * 1024]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, try t.dir.readFile(testing.io, "proj/build/zui_project.zig", &gb), "b.dependency(\"greet\"") != null);
    _ = try s.find(.{ .role = .button, .label = "Remove greet" });
    var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
    defer audit.deinit();
    try audit.expectAccessible(.{});
    // Removed: both byte for byte as before.
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Remove greet" }));
    try s.run();
    try testing.expectEqualStrings(zon_before, try t.dir.readFile(testing.io, "proj/build.zig.zon", &rb[1]));
    try testing.expectEqualStrings(zui_before, try t.dir.readFile(testing.io, "proj/zui.zon", &rb[0]));
}

/// The design file of the project at `t`'s root, or null.
fn designText(t: *testing.TmpDir, buf: []u8) ?[]const u8 {
    return t.dir.readFile(testing.io, ".zui-studio/design.json", buf) catch null;
}

fn openDesignProject(s: *Studio, t: *testing.TmpDir, buf: []u8) !void {
    const path = try Project.testProject(t, buf);
    try s.app.openProject(gpa, testing.io, path, null);
    try s.run();
}

fn movedTo(t: *testing.TmpDir, x: []const u8) !bool {
    var b: [64 * 1024]u8 = undefined;
    const text = designText(t, &b) orelse return false;
    return std.mem.indexOf(u8, text, x) != null;
}

test "autosave: an edit is on disk a moment after, written whole each time" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    for (0..5) |k| {
        s.app.doc.nodes[1].rect.x = @floatFromInt(1000 + k);
        var xb: [32]u8 = undefined;
        const want = try std.fmt.bufPrint(&xb, "\"x\": {d}", .{1000 + k});
        // Not yet: a moment after the edit.
        _ = try s.window();
        try s.run();
        try testing.expect(!try movedTo(&t, want));
        (try s.window()).advance(1500);
        try s.run();
        try testing.expect(try movedTo(&t, want));
        // Never half written: what's there reads whole.
        var rb: [64 * 1024]u8 = undefined;
        const v = try std.json.parseFromSlice(std.json.Value, gpa, designText(&t, &rb).?, .{});
        v.deinit();
    }
    try testing.expect(!std.mem.startsWith(u8, s.win.?.title(), "•"));
}

test "autosave off: the title marks unsaved changes; closing asks, each answer does what it says; Ctrl+S saves" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.settings.?.setBool("autosave", false);
    s.app.pref_autosave = false;
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    s.app.doc.nodes[1].rect.x = 777;
    _ = try s.window();
    try s.run();
    try testing.expect(std.mem.startsWith(u8, s.win.?.title(), "• "));
    try testing.expect(!try movedTo(&t, "\"x\": 777"));
    // Cancel: still open, nothing written.
    (try s.window()).inject(.close);
    try s.run();
    _ = try s.find(.{ .role = .dialog, .label = "Save Changes?" });
    var audit = try zui.testing.audit(gpa, .fromUi(&s.ui, s.win.?.bitmap()));
    defer audit.deinit();
    try audit.expectAccessible(.{});
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Cancel" }));
    try s.run();
    try testing.expect(!s.app.closed and !try movedTo(&t, "\"x\": 777"));
    // Ctrl+S: saved, the mark gone, closing asks nothing.
    zui.testing.press(try s.window(), .s, .{ .ctrl = true });
    try s.run();
    try testing.expect(try movedTo(&t, "\"x\": 777"));
    try testing.expect(!std.mem.startsWith(u8, s.win.?.title(), "•"));
    // Don't Save: closed, the edit not written.
    s.app.doc.nodes[1].rect.x = 778;
    (try s.window()).inject(.close);
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Don't Save" }));
    try s.run();
    try testing.expect(s.app.closed and !try movedTo(&t, "\"x\": 778"));
    // Save: written, then closed.
    s.app.closed = false;
    s.app.doc.nodes[1].rect.x = 779;
    _ = try s.window();
    try s.run();
    (try s.window()).inject(.close);
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Save" }));
    try s.run();
    try testing.expect(s.app.closed and try movedTo(&t, "\"x\": 779"));
}

test "a save that fails is said in an info bar, the edits kept, and goes through once it can" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    try t.dir.createDirPath(testing.io, ".zui-studio");
    var pb: [160]u8 = undefined;
    const sd = try std.fmt.bufPrint(&pb, ".zig-cache/tmp/{s}/.zui-studio\x00", .{t.sub_path});
    _ = std.os.linux.chmod(sd[0 .. sd.len - 1 :0], 0o555);
    defer _ = std.os.linux.chmod(sd[0 .. sd.len - 1 :0], 0o755);
    s.app.doc.nodes[1].rect.x = 555;
    (try s.window()).advance(1500);
    try s.run();
    _ = try s.find(.{ .role = .alert, .label_contains = "couldn't be saved" });
    try testing.expectEqual(@as(f32, 555), s.app.doc.nodes[1].rect.x);
    _ = std.os.linux.chmod(sd[0 .. sd.len - 1 :0], 0o755);
    s.app.doc.nodes[1].rect.x = 556;
    (try s.window()).advance(1500);
    try s.run();
    try testing.expect(try movedTo(&t, "\"x\": 556"));
    try testing.expectError(error.NoNode, s.find(.{ .role = .alert, .label_contains = "couldn't be saved" }));
}

test "Preferences › Editing › Save Automatically turns autosave off, kept in the studio's settings" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    try openPreferences(&s);
    zui.testing.click(try s.window(), try s.find(.{ .role = .list_item, .label = "Editing" }));
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .@"switch", .label = "Save Automatically" }));
    try s.run();
    try testing.expectEqual(false, s.app.settings.?.getBool("autosave").?);
}

fn layerNamed(s: *Studio, name: []const u8) !void {
    zui.testing.click(try s.window(), try s.find(.{ .role = .label, .label = name }));
    try s.run();
}

test "Delete, Ctrl+D, Ctrl+X and Ctrl+V on the selection, each one undo step" {
    var s: Studio = .init();
    defer s.deinit();
    try s.run();
    const n0 = s.app.doc.len;
    try layerNamed(&s, "Ellipse 1");
    zui.testing.press(try s.window(), .delete, .{});
    try s.run();
    try testing.expectEqual(n0 - 1, s.app.doc.len);
    zui.testing.press(try s.window(), .z, .{ .ctrl = true });
    try s.run();
    try testing.expectEqual(n0, s.app.doc.len);
    try testing.expectEqualStrings("Ellipse 1", s.app.doc.nodes[2].name());
    zui.testing.press(try s.window(), .z, .{ .ctrl = true, .shift = true });
    try s.run();
    try testing.expectEqual(n0 - 1, s.app.doc.len);
    zui.testing.press(try s.window(), .z, .{ .ctrl = true });
    try s.run();
    // Duplicate: offset by 10.
    try layerNamed(&s, "Rectangle 1");
    zui.testing.press(try s.window(), .d, .{ .ctrl = true });
    try s.run();
    try testing.expectEqual(n0 + 1, s.app.doc.len);
    try testing.expectEqual(s.app.doc.nodes[1].rect.x + 10, s.app.doc.nodes[n0].rect.x);
    zui.testing.press(try s.window(), .z, .{ .ctrl = true });
    try s.run();
    try testing.expectEqual(n0, s.app.doc.len);
    // Cut then paste: gone, then back, placed in view.
    try testing.expectEqual(@as(?u16, 1), s.app.doc.selected);
    zui.testing.press(try s.window(), .x, .{ .ctrl = true });
    try s.run();
    try testing.expectEqual(n0 - 1, s.app.doc.len);
    try testing.expect(s.win.?.clipboardAs(Document.clip_mime) != null);
    // The same window: its clipboard holds the copy.
    zui.testing.press(&s.win.?, .v, .{ .ctrl = true });
    try s.run();
    try testing.expectEqual(n0, s.app.doc.len);
    try testing.expectEqualStrings("Rectangle 1", s.app.doc.nodes[n0 - 1].name());
    zui.testing.press(try s.window(), .z, .{ .ctrl = true });
    try s.run();
    try testing.expectEqual(n0 - 1, s.app.doc.len);
}

test "nodes copied in one window paste in another with their fills and names; text pastes as a text node" {
    var a: Studio = .init();
    defer a.deinit();
    try a.run();
    try layerNamed(&a, "Frame 1");
    zui.testing.press(try a.window(), .c, .{ .ctrl = true });
    try a.run();
    const zon = try gpa.dupe(u8, a.win.?.clipboardAs(Document.clip_mime).?);
    defer gpa.free(zon);
    var b: Studio = .init();
    defer b.deinit();
    b.app.doc = .{};
    _ = try (try b.window()).setClipboardData(&.{.{ .mime = Document.clip_mime, .data = zon }});
    zui.testing.press(&b.win.?, .v, .{ .ctrl = true });
    try b.run();
    try testing.expectEqual(@as(u16, 4), b.app.doc.len);
    try testing.expectEqualStrings("Ellipse 1", b.app.doc.nodes[2].name());
    try testing.expectEqual(a.app.doc.nodes[2].fill, b.app.doc.nodes[2].fill);
    try testing.expectEqual(@as(?u16, 0), b.app.doc.nodes[2].parent);
    // Placed in view: its top-left where the view's is, a little in.
    try testing.expectEqual(-b.app.pan[0] / b.app.zoom + 40 / b.app.zoom, b.app.doc.nodes[0].rect.x);
    _ = try (try b.window()).setClipboardData(&.{.{ .mime = "text/plain;charset=utf-8", .data = "Hello there" }});
    zui.testing.press(&b.win.?, .v, .{ .ctrl = true });
    try b.run();
    try testing.expectEqual(@as(u16, 5), b.app.doc.len);
    try testing.expectEqual(Document.Kind.text, b.app.doc.nodes[4].kind);
    try testing.expectEqualStrings("Hello there", b.app.doc.nodes[4].name());
}

/// The window's clock run `ms` further, the frames due built.
fn later(s: *Studio, ms: i64) !void {
    s.win.?.advance(ms);
    try s.run();
}

test "autosave waits a moment after the last edit, not the first" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    s.app.doc.nodes[1].rect.x = 1001;
    try later(&s, 0);
    try later(&s, 900);
    s.app.doc.nodes[1].rect.x = 1002;
    try later(&s, 0);
    try later(&s, 900);
    try testing.expect(!try movedTo(&t, "\"x\": 1002"));
    try later(&s, 200);
    try testing.expect(try movedTo(&t, "\"x\": 1002"));
}

fn editingPrefs(s: *Studio) !void {
    try openPreferences(s);
    zui.testing.click(try s.window(), try s.find(.{ .role = .list_item, .label = "Editing" }));
    try s.run();
}

test "Save Automatically turned off works without the studio's settings, and drops a save on its way" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    s.ui.reduced_motion = true;
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    try editingPrefs(&s);
    // An edit's save on its way, then autosave off: not saved.
    s.app.doc.nodes[1].rect.x = 4242;
    try later(&s, 0);
    zui.testing.click(try s.window(), try s.find(.{ .role = .@"switch", .label = "Save Automatically" }));
    try s.run();
    try testing.expect(!(try s.find(.{ .role = .@"switch", .label = "Save Automatically" })).state.checked);
    try later(&s, 1500);
    try testing.expect(!try movedTo(&t, "\"x\": 4242"));
    try testing.expect(std.mem.startsWith(u8, s.win.?.title(), "• "));
    // Don't Save: nothing written as the project closes either.
    (try s.window()).inject(.close);
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Don't Save" }));
    try s.run();
    s.app.closeProject();
    try testing.expect(s.app.closed and !try movedTo(&t, "\"x\": 4242"));
}

test "a design saved empty opens empty; a project opened starts with no undo" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    try layerNamed(&s, "Ellipse 1");
    zui.testing.press(try s.window(), .delete, .{});
    try s.run();
    try testing.expect(s.app.history.canUndo());
    s.app.doc = .{};
    _ = try s.window();
    try s.run();
    zui.testing.press(try s.window(), .s, .{ .ctrl = true });
    try s.run();
    s.app.closeProject();
    s.app.doc = .sample();
    try s.app.openProject(gpa, testing.io, try Project.testProject(&t, &b), null);
    try testing.expectEqual(@as(u16, 0), s.app.doc.len);
    try testing.expect(!s.app.history.canUndo());
}

test "New Project with changes unsaved asks first: Cancel keeps the project, Don't Save opens the new one" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    s.ui.reduced_motion = true;
    try s.app.settings.?.setBool("autosave", false);
    s.app.pref_autosave = false;
    var b: [2][128]u8 = undefined;
    try openDesignProject(&s, &t, &b[0]);
    const old = try gpa.dupe(u8, s.app.project.?.path);
    defer gpa.free(old);
    s.app.doc.nodes[1].rect.x = 3131;
    _ = try s.window();
    try s.run();
    try openNewProject(&s);
    try typeInto(&s, "Name", "Two");
    try typeInto(&s, "Folder", try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/two", .{t.sub_path}));
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    const ask = try s.find(.{ .role = .dialog, .label = "Save Changes?" });
    zui.testing.click(try s.window(), try zui.testing.Finder.of(&s.ui).within(ask).one(.{ .role = .button, .label = "Cancel" }));
    try s.run();
    try testing.expectEqualStrings(old, s.app.project.?.path);
    try testing.expect(s.app.unsaved);
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, "two/zui.zon", .{}));
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Don't Save" }));
    try s.run();
    try testing.expect(std.mem.endsWith(u8, s.app.project.?.path, "two"));
    try testing.expect(!try movedTo(&t, "\"x\": 3131"));
}

test "a window closing after its save failed asks, and stays open" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    var b: [128]u8 = undefined;
    try openDesignProject(&s, &t, &b);
    try t.dir.createDirPath(testing.io, ".zui-studio");
    var pb: [160]u8 = undefined;
    const sd = try std.fmt.bufPrint(&pb, ".zig-cache/tmp/{s}/.zui-studio\x00", .{t.sub_path});
    _ = std.os.linux.chmod(sd[0 .. sd.len - 1 :0], 0o555);
    defer _ = std.os.linux.chmod(sd[0 .. sd.len - 1 :0], 0o755);
    s.app.doc.nodes[1].rect.x = 555;
    (try s.window()).advance(1500);
    try s.run();
    _ = try s.find(.{ .role = .alert, .label_contains = "couldn't be saved" });
    (try s.window()).inject(.close);
    try s.run();
    try testing.expect(!s.app.closed);
    _ = try s.find(.{ .role = .dialog, .label = "Save Changes?" });
    // Save failing again: still open.
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Save" }));
    try s.run();
    try testing.expect(!s.app.closed);
}

test "a fetch stopped puts build.zig.zon back as it was" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try packagesProject(&t);
    try toolchain.fakeZig(&t, "bin/zig",
        \\if [ "$1" = version ]; then echo 0.17.0; exit 0; fi
        \\echo changed > build.zig.zon; exec sleep 30
    );
    var b: [2][128]u8 = undefined;
    var s = try studioIn(&t, try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path}));
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/proj", .{t.sub_path}), null);
    try settleUntil(&s, zigKnown);
    zui.testing.press(try s.window(), .p, .{ .ctrl = true, .shift = true });
    try s.run();
    try addPackage(&s, "greet", "/x");
    var rb: [4096]u8 = undefined;
    for (0..300) |_| {
        if (std.mem.eql(u8, "changed\n", t.dir.readFile(testing.io, "proj/build.zig.zon", &rb) catch "")) break;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.TimedOut;
    try testing.expect(building(&s.app));
    zui.testing.press(try s.window(), .f5, .{ .shift = true });
    try settleUntil(&s, fetchDone);
    try testing.expectEqualStrings(zon_before, try t.dir.readFile(testing.io, "proj/build.zig.zon", &rb));
    try testing.expect(std.mem.indexOf(u8, s.app.pkg_status.items, "wasn't added") != null);
}

fn folderValue(s: *Studio) ![]const u8 {
    return (try s.find(.{ .role = .text_input, .label = "Folder" })).value;
}

test "New Project's folder: <home>/ZuiStudioProjects/<name>, following the name until edited; the dialog opens in the root, a folder picked there the parent; the root made on Create" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s: Studio = .init();
    defer s.deinit();
    defer s.app.closeProject();
    s.ui.reduced_motion = true;
    var hb: [128]u8 = undefined;
    const home = try std.fmt.bufPrint(&hb, ".zig-cache/tmp/{s}/home", .{t.sub_path});
    try t.dir.createDirPath(testing.io, "home");
    s.app.home = home;
    var wb: [256]u8 = undefined;
    try openNewProject(&s);
    try testing.expectEqualStrings("", try folderValue(&s));
    try typeInto(&s, "Name", "My Notes");
    try testing.expectEqualStrings(try std.fmt.bufPrint(&wb, "{s}/ZuiStudioProjects/My-Notes", .{home}), try folderValue(&s));
    try typeInto(&s, "Name", " Two");
    try testing.expectEqualStrings(try std.fmt.bufPrint(&wb, "{s}/ZuiStudioProjects/My-Notes-Two", .{home}), try folderValue(&s));
    // Not made by the form alone.
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, "home/ZuiStudioProjects", .{}));
    // The dialog's starting folder; a folder picked there the parent.
    try testing.expectEqualStrings(try std.fmt.bufPrint(&wb, "{s}/ZuiStudioProjects", .{home}), s.app.chooserOptions().current_folder);
    try s.app.tookParent("/srv/work");
    try testing.expectEqualStrings("/srv/work/My-Notes-Two", s.app.new_form.values.folder.items);
    try testing.expectEqualStrings("/srv/work", s.app.chooserOptions().current_folder);
    try s.app.tookParent(try std.fmt.bufPrint(&wb, "{s}/ZuiStudioProjects", .{home}));
    // Created: the root made, 0700, the project in it.
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Create" }));
    try s.run();
    const st = try t.dir.statFile(testing.io, "home/ZuiStudioProjects", .{});
    try testing.expectEqual(@as(std.posix.mode_t, 0o700), st.permissions.toMode() & 0o777);
    _ = try t.dir.statFile(testing.io, "home/ZuiStudioProjects/My-Notes-Two/zui.zon", .{});
    // Edited by hand: the name no longer moves it; a name with nothing a
    // path holds gives none.
    try openNewProject(&s);
    try typeInto(&s, "Name", "///");
    try testing.expectEqualStrings("", try folderValue(&s));
    try typeInto(&s, "Folder", "/tmp/mine");
    try typeInto(&s, "Name", "Other");
    try testing.expectEqualStrings("/tmp/mine", try folderValue(&s));
}

test "New Project's folder with no home and no root set starts empty, as before" {
    var s: Studio = .init();
    defer s.deinit();
    s.ui.reduced_motion = true;
    try openNewProject(&s);
    try typeInto(&s, "Name", "My Notes");
    try testing.expectEqualStrings("", try folderValue(&s));
    try testing.expectEqualStrings("", s.app.chooserOptions().current_folder);
}

test "an applied Zig for all projects is used without the studio's settings" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "old/zig", "echo 0.16.0");
    var s: Studio = .init();
    defer s.deinit();
    s.ui.reduced_motion = true;
    try openPreferences(&s);
    try settleUntil(&s, zigKnown);
    var b: [128]u8 = undefined;
    try typeInto(&s, "Zig for All Projects", try std.fmt.bufPrint(&b, ".zig-cache/tmp/{s}/old/zig", .{t.sub_path}));
    zui.testing.click(try s.window(), try s.find(.{ .role = .button, .label = "Apply" }));
    try settleUntil(&s, zigKnown);
    _ = try s.find(.{ .label_contains = "is Zig 0.16.0; zui needs 0.17." });
}

test "a project with no design opens on the studio's own, not the last project's canvas" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var s = try studioIn(&t, "");
    defer s.deinit();
    defer s.app.closeProject();
    s.app.pref_autosave = false;
    var b: [2][128]u8 = undefined;
    try openDesignProject(&s, &t, &b[0]);
    s.app.doc.nodes[1].rect.x = 9999;
    _ = try s.window();
    try s.run();
    // Don't Save, then another project with no design file.
    s.app.unsaved = false;
    try t.dir.createDirPath(testing.io, "other");
    try t.dir.writeFile(testing.io, .{ .sub_path = "other/zui.zon", .data = Project.manifest_text });
    try s.app.openProject(gpa, testing.io, try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/other", .{t.sub_path}), null);
    try testing.expect(s.app.doc.nodes[1].rect.x != 9999);
}

test "a stopped fetch whose build.zig.zon can't be put back keeps it to put back, said, and does before the next change" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try packagesProject(&t);
    try toolchain.fakeZig(&t, "bin/zig",
        \\if [ "$1" = version ]; then echo 0.17.0; exit 0; fi
        \\echo changed > build.zig.zon; exec sleep 30
    );
    var b: [2][128]u8 = undefined;
    var s = try studioIn(&t, try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path}));
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/proj", .{t.sub_path}), null);
    try settleUntil(&s, zigKnown);
    zui.testing.press(try s.window(), .p, .{ .ctrl = true, .shift = true });
    try s.run();
    try addPackage(&s, "greet", "/x");
    var rb: [4096]u8 = undefined;
    for (0..300) |_| {
        if (std.mem.eql(u8, "changed\n", t.dir.readFile(testing.io, "proj/build.zig.zon", &rb) catch "")) break;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.TimedOut;
    var pb: [160]u8 = undefined;
    const pd = try std.fmt.bufPrint(&pb, ".zig-cache/tmp/{s}/proj\x00", .{t.sub_path});
    _ = std.os.linux.chmod(pd[0 .. pd.len - 1 :0], 0o555);
    defer _ = std.os.linux.chmod(pd[0 .. pd.len - 1 :0], 0o755);
    zui.testing.press(try s.window(), .f5, .{ .shift = true });
    try settleUntil(&s, notBuilding);
    for (0..50) |_| {
        if (std.mem.indexOf(u8, s.app.pkg_status.items, "couldn't be put back") != null) break;
        _ = try s.window();
        try s.run();
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.TimedOut;
    try testing.expect(s.app.pkg_before != null);
    _ = std.os.linux.chmod(pd[0 .. pd.len - 1 :0], 0o755);
    // The next change puts it back first (this one refused after).
    try addPackage(&s, "my-pkg", "/x");
    try testing.expectEqualStrings(zon_before, try t.dir.readFile(testing.io, "proj/build.zig.zon", &rb));
    try testing.expect(s.app.pkg_before == null);
}

test "Build and Run wait while a stopped fetch's build.zig.zon can't be put back" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try packagesProject(&t);
    try toolchain.fakeZig(&t, "bin/zig",
        \\if [ "$1" = version ]; then echo 0.17.0; exit 0; fi
        \\echo changed > build.zig.zon; exec sleep 30
    );
    var b: [2][128]u8 = undefined;
    var s = try studioIn(&t, try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/bin", .{t.sub_path}));
    defer s.deinit();
    defer s.app.closeProject();
    try s.app.openProject(gpa, testing.io, try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/proj", .{t.sub_path}), null);
    try settleUntil(&s, zigKnown);
    zui.testing.press(try s.window(), .p, .{ .ctrl = true, .shift = true });
    try s.run();
    try addPackage(&s, "greet", "/x");
    var rb: [4096]u8 = undefined;
    for (0..300) |_| {
        if (std.mem.eql(u8, "changed\n", t.dir.readFile(testing.io, "proj/build.zig.zon", &rb) catch "")) break;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.TimedOut;
    var pb: [160]u8 = undefined;
    const pd = try std.fmt.bufPrint(&pb, ".zig-cache/tmp/{s}/proj\x00", .{t.sub_path});
    _ = std.os.linux.chmod(pd[0 .. pd.len - 1 :0], 0o555);
    defer _ = std.os.linux.chmod(pd[0 .. pd.len - 1 :0], 0o755);
    zui.testing.press(try s.window(), .f5, .{ .shift = true });
    try settleUntil(&s, notBuilding);
    for (0..50) |_| {
        if (std.mem.indexOf(u8, s.app.pkg_status.items, "couldn't be put back") != null) break;
        _ = try s.window();
        try s.run();
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.TimedOut;
    try testing.expect(s.app.pkg_before != null);
    for ([_]zui.Key{ .b, .f5 }) |k| {
        zui.testing.press(try s.window(), k, if (k == .b) .{ .ctrl = true } else .{});
        try s.run();
        try testing.expect(s.app.job.?.kind == .fetch and !building(&s.app));
        try testing.expect(std.mem.indexOf(u8, s.app.build_output.items, "put back") != null);
    }
}
