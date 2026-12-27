//! The app's state, its messages and what they do.

const std = @import("std");
const zui = @import("zui");
const greet = @import("greet");

const App = @This();

/// The icons the screens name (`.icon = .star`).
pub const icons = @import("project").icons;

/// What the screen sends.
pub const Msg = union(enum) { clicked };

clicks: u32 = 0,

/// The app after `msg`.
pub fn update(app: *App, f: *zui.Ui.Frame, msg: Msg) void {
    _ = f;
    switch (msg) {
        .clicked => app.clicks += 1,
    }
}

/// The package's greeting, for the tests.
pub const greeting = greet.hello;
