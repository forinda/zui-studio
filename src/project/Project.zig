//! A project open in the studio: its folder, its manifest (`zui.zon`) and
//! the studio's own state for it, kept in `.zui-studio/state.json` inside
//! it (docs/architecture.md, "Studio-only state"): the panels' layout
//! (`DockLayout.write`'s text), the screens open, each with its zoom and
//! scroll, the one shown and the selection. The state is `zui.Persisted`:
//! a file missing, broken (kept aside as `state.json.broken`) or written
//! by a newer studio (left alone, never written) is the defaults; the
//! project's own files are only ever read here. No UI.

const std = @import("std");
const zui = @import("zui");
const Manifest = @import("Manifest.zig");
const Allocator = std.mem.Allocator;

const Project = @This();

/// The studio's folder in a project, and its state file there.
pub const state_dir = ".zui-studio";
pub const state_file = "state.json";

/// A screen open in the studio: its path in the project, zoom (1 is 100
/// %) and where the document's origin is in the canvas.
pub const View = struct {
    screen: std.ArrayList(u8) = .empty,
    zoom: f32 = 1,
    pan_x: f32 = 48,
    pan_y: f32 = 48,
};

/// What the studio keeps of a project between sessions.
pub const State = struct {
    /// The panels' arrangement, `DockLayout.write`'s text; empty: the
    /// studio's own.
    layout: std.ArrayList(u8) = .empty,
    /// The screens open, in their tabs' order.
    open: std.ArrayList(View) = .empty,
    /// The one shown, an index into `open`.
    shown: u32 = 0,
    /// The selected node of the shown screen.
    selected: ?u32 = null,
};

/// The state as kept on disk.
pub const Stored = zui.Persisted(State, .{});

gpa: Allocator,
/// The project's folder (owned).
path: []u8,
manifest: Manifest,
state: Stored,

/// Opens the project in folder `path`: its manifest read (a refusal
/// `Manifest.load`'s error, said in `problem`), its state read.
pub fn open(gpa: Allocator, io: std.Io, path: []const u8, problem: ?*Manifest.Problem) !Project {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    const bytes = dir.readFileAlloc(io, "zui.zon", gpa, .limited(Manifest.max_bytes + 1)) catch |e| switch (e) {
        error.StreamTooLong => return error.TooLarge,
        else => return e,
    };
    defer gpa.free(bytes);
    var manifest = try Manifest.load(gpa, bytes, problem);
    errdefer manifest.deinit();
    const owned = try gpa.dupe(u8, path);
    errdefer gpa.free(owned);
    const sdir = try std.fs.path.join(gpa, &.{ path, state_dir });
    defer gpa.free(sdir);
    const state = try Stored.load(gpa, io, sdir, state_file, .{});
    return .{ .gpa = gpa, .path = owned, .manifest = manifest, .state = state };
}

/// Closes the project, its state saved first when it changed (a failure
/// logged: the state is the studio's, the project loses nothing).
pub fn close(p: *Project) void {
    p.state.deinit();
    p.manifest.deinit();
    p.gpa.free(p.path);
    p.* = undefined;
}

/// The view of the shown screen: the one at `shown`, else (none open) one
/// of the main window's screen opened.
pub fn shownView(p: *Project) !*View {
    const s = &p.state.value;
    if (s.open.items.len == 0) {
        var v: View = .{};
        try v.screen.appendSlice(p.gpa, p.manifest.windows[0].screen);
        errdefer v.screen.deinit(p.gpa);
        try s.open.append(p.gpa, v);
        s.shown = 0;
    }
    if (s.shown >= s.open.items.len) s.shown = 0;
    return &s.open.items[s.shown];
}

/// Replaces the stored layout text with `text`.
pub fn setLayout(p: *Project, text: []const u8) !void {
    p.state.value.layout.clearRetainingCapacity();
    try p.state.value.layout.appendSlice(p.gpa, text);
}

const testing = std.testing;

const manifest_text =
    \\.{
    \\    .format = 1,
    \\    .id = "org.example.notes",
    \\    .name = "Notes",
    \\    .windows = .{ .main = .{ .screen = "screens/main.zon" } },
    \\}
    \\
;

/// A project in a temporary folder; its path from the working directory.
pub fn testProject(t: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    try t.dir.writeFile(testing.io, .{ .sub_path = "zui.zon", .data = manifest_text });
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{t.sub_path});
}

test "the state comes back as it was left" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    {
        var p = try open(testing.allocator, testing.io, path, null);
        defer p.close();
        try testing.expectEqualStrings("Notes", p.manifest.name);
        const v = try p.shownView();
        try testing.expectEqualStrings("screens/main.zon", v.screen.items);
        v.zoom = 2;
        v.pan_x = 10;
        try p.setLayout("(row 1 (stack 0 a))");
        p.state.value.selected = 3;
        p.state.changed(0);
    }
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    try testing.expectEqual(null, p.state.problem);
    const v = try p.shownView();
    try testing.expectEqual(2, v.zoom);
    try testing.expectEqual(10, v.pan_x);
    try testing.expectEqualStrings("(row 1 (stack 0 a))", p.state.value.layout.items);
    try testing.expectEqual(3, p.state.value.selected);
}

fn expectProjectUntouched(t: *std.testing.TmpDir) !void {
    var buf: [512]u8 = undefined;
    try testing.expectEqualStrings(manifest_text, try t.dir.readFile(testing.io, "zui.zon", &buf));
}

test "a broken state file is kept aside, the state the defaults, the project untouched" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    try t.dir.createDirPath(testing.io, state_dir);
    try t.dir.writeFile(testing.io, .{ .sub_path = state_dir ++ "/" ++ state_file, .data = "{\"version\": 1, \"value\": {\"layout\": 7" });
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    try testing.expect(p.state.problem.? == .kept_aside);
    try testing.expectEqual(1, (try p.shownView()).zoom);
    _ = try t.dir.statFile(testing.io, state_dir ++ "/" ++ state_file ++ ".broken", .{});
    try expectProjectUntouched(&t);
}

test "a newer studio's state is left alone, never written over" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    try t.dir.createDirPath(testing.io, state_dir);
    const newer = "{\"version\": 99, \"value\": {}}";
    try t.dir.writeFile(testing.io, .{ .sub_path = state_dir ++ "/" ++ state_file, .data = newer });
    {
        var p = try open(testing.allocator, testing.io, path, null);
        defer p.close();
        try testing.expect(p.state.read_only);
        (try p.shownView()).zoom = 3;
        p.state.changed(0);
    }
    var b2: [64]u8 = undefined;
    try testing.expectEqualStrings(newer, try t.dir.readFile(testing.io, state_dir ++ "/" ++ state_file, &b2));
    try expectProjectUntouched(&t);
}

test "deleting .zui-studio loses nothing of the project" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    {
        var p = try open(testing.allocator, testing.io, path, null);
        defer p.close();
        (try p.shownView()).zoom = 2;
        p.state.changed(0);
    }
    try t.dir.deleteTree(testing.io, state_dir);
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    try testing.expectEqualStrings("org.example.notes", p.manifest.id);
    try testing.expectEqual(1, (try p.shownView()).zoom);
    try expectProjectUntouched(&t);
}

test "a project whose manifest doesn't read isn't opened" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    try t.dir.writeFile(testing.io, .{ .sub_path = "zui.zon", .data = ".{ .format = 2 }" });
    var buf: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{t.sub_path});
    var problem: Manifest.Problem = .{};
    defer problem.deinit();
    try testing.expectError(error.TooNew, open(testing.allocator, testing.io, path, &problem));
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, state_dir, .{}));
}
