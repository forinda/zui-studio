//! zui Studio: a visual UI designer on zui. `zig build run` opens its
//! window (Linux: Wayland, else X11); `zig build test` runs its tests,
//! the window driven headless.

const std = @import("std");
const zui = @import("zui");
pub const App = @import("App.zig");

/// zui logs every Wayland message at `debug`; keep the terminal quiet.
pub const std_options: std.Options = .{ .log_level = .info };

const app_id = "org.forinda.ZuiStudio";

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var ui = zui.Ui.init(gpa);
    // The studio answers a close: "Save Changes?" when edits aren't saved.
    ui.confirm_close = true;
    defer ui.deinit();
    var window = try zui.Window.openFromEnv(gpa, init.environ_map, "zui Studio", null);
    defer window.close();
    window.setAppId(app_id) catch {};
    var app: App = try .init(gpa);
    defer app.deinit();
    const env = init.environ_map;
    app.places = .{ .path = env.get("PATH") orelse "", .home = env.get("HOME") };
    app.home = env.get("HOME");
    if (zui.paths.dirs(gpa, env, app_id)) |dirs_| {
        var dirs = dirs_;
        defer dirs.deinit(gpa);
        const settings = zui.Settings.load(gpa, init.io, dirs.config, "settings.conf") catch |e| blk: {
            std.log.scoped(.studio).info("the studio's settings don't read ({t}): starting from the defaults", .{e});
            break :blk try zui.Settings.init(gpa, init.io, dirs.config, "settings.conf");
        };
        try app.useSettings(settings);
    } else |e| std.log.scoped(.studio).info("no folder for the studio's settings ({t}): they aren't kept", .{e});
    try ui.run(init.io, &window, &app, App.build);
}

test {
    _ = @import("Document.zig");
    _ = @import("tests.zig");
    _ = @import("project/Manifest.zig");
    _ = @import("project/build_file.zig");
    _ = @import("project/Project.zig");
    _ = @import("project/starter.zig");
    _ = @import("project/toolchain.zig");
    _ = @import("project/build_run.zig");
    _ = @import("project/packages.zig");
}
