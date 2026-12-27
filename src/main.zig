//! zui Studio: a visual UI designer on zui. `zig build run` opens its
//! window (Linux: Wayland, else X11); `zig build test` runs its tests,
//! the window driven headless.

const std = @import("std");
const zui = @import("zui");
pub const App = @import("App.zig");

/// zui logs every Wayland message at `debug`; keep the terminal quiet.
pub const std_options: std.Options = .{ .log_level = .info };

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var ui = zui.Ui.init(gpa);
    defer ui.deinit();
    var window = try zui.Window.openFromEnv(gpa, init.environ_map, "zui Studio", null);
    defer window.close();
    window.setAppId("org.forinda.ZuiStudio") catch {};
    var app: App = try .init(gpa);
    defer app.deinit();
    try ui.run(init.io, &window, &app, App.build);
}

test {
    _ = @import("Document.zig");
    _ = @import("tests.zig");
    _ = @import("project/Manifest.zig");
    _ = @import("project/build_file.zig");
    _ = @import("project/Project.zig");
    _ = @import("project/starter.zig");
}
