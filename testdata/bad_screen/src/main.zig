//! An app whose screen names a message it doesn't have.

const std = @import("std");
const zui = @import("zui");
const project = @import("project");

const App = struct {
    pub const Msg = union(enum) { clicked };
    pub fn update(_: *App, _: *zui.Ui.Frame, _: Msg) void {}
};

pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try project.run(App, init, &app);
}
