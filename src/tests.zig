//! zui Studio driven headless: each step a run of a `zui.headless.Window`
//! with input queued, the app's state and the semantic tree checked
//! after (`zui.testing` finders), the first frame audited for
//! accessibility, the window matched against its golden.

const std = @import("std");
const zui = @import("zui");
const App = @import("App.zig");

const testing = std.testing;
const gpa = testing.allocator;
const width = 1280;
const height = 800;

/// A Ui and the app it runs.
const Studio = struct {
    ui: zui.Ui,
    app: App = .{},
    win: ?zui.headless.Window = null,

    fn init() Studio {
        return .{ .ui = zui.Ui.init(gpa) };
    }

    fn deinit(s: *Studio) void {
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
