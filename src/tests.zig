//! zui Studio driven headless: each step a run of a `zui.headless.Window`
//! with input queued, the app's state and the semantic tree checked
//! after (`zui.testing` finders), the first frame audited for
//! accessibility, the window matched against its golden.

const std = @import("std");
const zui = @import("zui");
const App = @import("App.zig");
const Project = @import("project/Project.zig");
const starter = @import("project/starter.zig");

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
        return .{ .ui = zui.Ui.init(gpa), .app = App.init(gpa) catch @panic("out of memory") };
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

test "a project closed and opened again comes back as it was: layout, zoom, scroll, selection" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try Project.testProject(&t, &buf);
    const moved = "(row 1 (stack 0 properties) 4 (stack 0 canvas) 1 (stack 0 layers assets))";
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
