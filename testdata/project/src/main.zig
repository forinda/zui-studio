//! Opens the main window from `project` alone and runs the app.

const std = @import("std");
const zui = @import("zui");
const project = @import("project");
const App = @import("App.zig");

/// Runs the app in its main window.
pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try project.run(App, init, &app);
}

test "the main screen's first frame, its asset and its package" {
    const gpa = std.testing.allocator;
    var ui = zui.Ui.init(gpa);
    defer ui.deinit();
    var styles: ?zui.Styles = null;
    defer if (styles) |*s| s.deinit();
    try project.setUp(&ui, &styles);
    try std.testing.expect(styles != null);
    try std.testing.expectEqualStrings("org.example.testapp", ui.app_id);
    var win = try zui.headless.Window.open(gpa, 640, 480, 1);
    defer win.close();
    var app: App = .{};
    try ui.run(std.testing.io, &win, &app, project.build(App));
    const finder = zui.testing.Finder.of(&ui);
    _ = try finder.one(.{ .role = .label, .label = "Hello from a package" });
    const button = try finder.one(.{ .role = .button, .label = "Click" });
    zui.testing.click(&win, button);
    try ui.run(std.testing.io, &win, &app, project.build(App));
    try std.testing.expectEqual(1, app.clicks);
    try std.testing.expectEqual(.png, project.assets.dot.kind);
    try std.testing.expectEqualStrings("Hello", App.greeting);
    try std.testing.expectEqual(640, project.windows[0].size[0]);
}
