//! An app whose screen names a message it doesn't have.

const std = @import("std");
const zui = @import("zui");
const project = @import("project");

const App = struct {
    /// What a screen may send: no `.not_a_message`.
    pub const Msg = union(enum) { clicked };
    /// Nothing changes.
    pub fn update(_: *App, _: *zui.Ui.Frame, _: Msg) void {}
};

/// Never runs: the screen doesn't compile.
pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    try project.run(App, init, &app);
}
