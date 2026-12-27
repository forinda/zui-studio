//! The studio's project operations on the command line, for its build's
//! tests and for refreshing `testdata/`: `regenerate <dir>` writes a
//! project's `build/zui_project.zig` from its `zui.zon` (when it
//! differs); `new <dir> <name> <id>` writes New Project's starter as
//! `<dir>`.
//!
//!     zig build project -- regenerate testdata/project

const std = @import("std");
const studio = @import("studio");

/// `regenerate <dir>` or `new <dir> <name> <id>`; the exit code.
pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var err_buf: [1024]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(io, &err_buf);
    const err = &stderr.interface;
    defer err.flush() catch {};
    if (args.len == 3 and std.mem.eql(u8, args[1], "regenerate")) {
        var dir = try std.Io.Dir.cwd().openDir(io, args[2], .{ .iterate = true });
        defer dir.close(io);
        var problem: studio.Manifest.Problem = .{};
        defer problem.deinit();
        const outcome = studio.build_file.regenerate(gpa, io, dir, &problem) catch |e| {
            try err.print("{s}/zui.zon: {t}\n{f}", .{ args[2], e, problem.fmt("zui.zon") });
            return 1;
        };
        try err.print("{s}: {t}\n", .{ args[2], outcome });
        return 0;
    }
    if (args.len == 5 and std.mem.eql(u8, args[1], "new")) {
        studio.starter.create(gpa, io, args[2], .{ .name = args[3], .id = args[4] }, .refuse) catch |e| {
            try err.print("{s}: {t}\n", .{ args[2], e });
            return 1;
        };
        return 0;
    }
    try err.writeAll("usage: project regenerate <dir> | project new <dir> <name> <id>\n");
    return 2;
}
