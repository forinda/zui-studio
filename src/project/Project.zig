//! A project open in the studio: its folder, its manifest (`zui.zon`) and
//! the studio's own state for it, kept in `.zui-studio/state.json` inside
//! it (docs/architecture.md, "Studio-only state"): the panels' layout
//! (`DockLayout.write`'s text), the screens open, each with its zoom and
//! scroll, the one shown and the selection. The state is `zui.Persisted`:
//! a file missing, broken (kept aside as `state.json.broken`) or written
//! by a newer studio (left alone, never written) is the defaults, and so
//! is a `.zui-studio` that is a link or a file (never followed, never
//! written); the project's own files are only ever read here. No UI.

const std = @import("std");
const zui = @import("zui");
const Manifest = @import("Manifest.zig");
const Document = @import("../Document.zig");
const packages = @import("packages.zig");
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.project);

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
/// The design as kept on disk (`Document.Stored`).
pub const Design = zui.Persisted(Document.Stored, .{});
/// The design's file in `state_dir`.
pub const design_file = "design.json";

gpa: Allocator,
io: std.Io,
/// The project's folder (owned).
path: []u8,
manifest: Manifest,
state: Stored,
design: Design,
/// Whether a design file was there and read (an empty design is one).
design_found: bool = false,

/// Opens the project in folder `path`: its manifest read (a refusal
/// `Manifest.load`'s error, said in `problem`), its state read.
pub fn open(gpa: Allocator, io: std.Io, path: []const u8, problem: ?*Manifest.Problem) !Project {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    const bytes = dir.readFileAlloc(io, "zui.zon", gpa, .limited(Manifest.max_bytes + 1)) catch |e| switch (e) {
        error.StreamTooLong => return Manifest.refuseTooLarge(gpa, problem),
        else => return e,
    };
    defer gpa.free(bytes);
    var manifest = try Manifest.load(gpa, bytes, problem);
    errdefer manifest.deinit();
    const owned = try gpa.dupe(u8, path);
    errdefer gpa.free(owned);
    const sdir = try std.fs.path.join(gpa, &.{ path, state_dir });
    defer gpa.free(sdir);
    const state: Stored = if (stateDirSafe(io, dir)) try Stored.load(gpa, io, sdir, state_file, .{}) else blk: {
        // Never followed: the defaults, never written (nothing read, so
        // nothing is kept aside where a link points either).
        log.info("{s} isn't a folder of the project's own (a link or a file): the studio's state isn't kept", .{state_dir});
        const d = try gpa.dupe(u8, sdir);
        errdefer gpa.free(d);
        break :blk .{ .value = .{}, .gpa = gpa, .io = io, .opts = .{}, .dir = d, .name = try gpa.dupe(u8, state_file), .read_only = true, .problem = .unreadable };
    };
    var st = state;
    errdefer st.deinit();
    const design: Design = if (!st.read_only) try Design.load(gpa, io, sdir, design_file, .{}) else blk: {
        const d = try gpa.dupe(u8, sdir);
        errdefer gpa.free(d);
        break :blk .{ .value = .{}, .gpa = gpa, .io = io, .opts = .{}, .dir = d, .name = try gpa.dupe(u8, design_file), .read_only = true, .problem = .unreadable };
    };
    const found = !design.read_only and design.problem == null and
        if (dir.statFile(io, state_dir ++ "/" ++ design_file, .{ .follow_symlinks = false })) |_| true else |_| false;
    return .{ .gpa = gpa, .io = io, .path = owned, .manifest = manifest, .state = st, .design = design, .design_found = found };
}

/// Whether the project's `.zui-studio` is missing or a real folder (not
/// followed: a link to elsewhere, or a file, isn't), and its state file
/// no link.
// ponytail: zui's `Persisted` takes a path, not an opened folder, so the
// check is made before it reads and again before it saves; a swap between
// the check and the save's open is a window left (z-ui gap: `Persisted`
// on a `std.Io.Dir`).
fn stateDirSafe(io: std.Io, dir: std.Io.Dir) bool {
    const st = dir.statFile(io, state_dir, .{ .follow_symlinks = false }) catch |e| return e == error.FileNotFound;
    if (st.kind != .directory) return false;
    // Nor the state file a link (read through it, kept aside as it).
    for ([_][]const u8{ state_dir ++ "/" ++ state_file, state_dir ++ "/" ++ design_file }) |name| {
        const file = dir.statFile(io, name, .{ .follow_symlinks = false }) catch |e| {
            if (e == error.FileNotFound) continue;
            return false;
        };
        if (file.kind == .sym_link) return false;
    }
    return true;
}

/// Saves the studio's state for the project now, unless `.zui-studio`
/// or its state file became a link or a file since it opened (then
/// read-only from here on, nothing written). Every save goes through it.
pub fn save(p: *Project) !void {
    p.recheck();
    if (!p.state.read_only) try p.state.save();
}

/// `stateDirSafe` again, before anything is written: unsafe, read-only.
fn recheck(p: *Project) void {
    if (p.state.read_only) return;
    const safe = if (std.Io.Dir.cwd().openDir(p.io, p.path, .{})) |d| blk: {
        var dd = d;
        defer dd.close(p.io);
        break :blk stateDirSafe(p.io, dd);
    } else |_| false;
    if (!safe) {
        log.info("{s} changed to a link or a file: the studio's state isn't saved", .{state_dir});
        p.state.read_only = true;
        p.design.read_only = true;
    }
}

/// Saves the design now (`state_dir` checked first, as every save).
pub fn saveDesign(p: *Project) !void {
    p.recheck();
    if (p.design.read_only) return error.ReadOnly;
    try p.design.save();
}

/// Closes the project, its state saved first when it changed (a failure
/// logged: the state is the studio's, the project loses nothing).
pub fn close(p: *Project) void {
    p.recheck();
    // What wasn't saved isn't written behind the person's back (autosave
    // saved it already; with it off they chose).
    p.design.dirty = false;
    p.design.deinit();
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

/// Writes the manifest, as it now is, to `zui.zon`: a temporary file in
/// the project's folder renamed over it (a link there replaced, never
/// followed), so a failure leaves the file as it was.
pub fn saveManifest(p: *Project) !void {
    var out: std.Io.Writer.Allocating = .init(p.gpa);
    defer out.deinit();
    try p.manifest.write(&out.writer);
    // Only what the studio reads back: a project it can't open again
    // is never written.
    var check = Manifest.load(p.gpa, out.written(), null) catch |e| return if (e == error.OutOfMemory) e else error.Invalid;
    check.deinit();
    try writeAtomic(p.io, p.path, "zui.zon", out.written());
}

/// `bytes` into `dir`/`name` atomically (temporary file, sync, rename).
pub fn writeAtomic(io: std.Io, dir_path: []const u8, name: []const u8, bytes: []const u8) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{});
    defer dir.close(io);
    var file = try dir.createFileAtomic(io, name, .{ .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, bytes);
    try file.file.sync(io);
    try file.replace(io);
}

/// Sets the project's own Zig (`.zig`; empty: none) and saves the manifest.
pub fn setZig(p: *Project, path: []const u8) !void {
    const old = p.manifest.zig;
    p.manifest.zig = if (path.len == 0) null else try p.manifest.arena.allocator().dupe(u8, path);
    errdefer p.manifest.zig = old;
    try p.saveManifest();
}

/// Names package `name` (its dependency and module both) in `zui.zon`,
/// edited as text (the person's formatting kept), read back and checked
/// before it's written.
pub fn addPackage(p: *Project, name: []const u8) !void {
    const text = try p.readManifestText();
    defer p.gpa.free(text);
    const new = try packages.withPackage(p.gpa, text, name);
    defer p.gpa.free(new);
    try p.replaceManifest(new);
}

/// Takes package `name` out of `zui.zon` and its dependency out of
/// `build.zig.zon`, both as text.
pub fn removePackage(p: *Project, name: []const u8) !void {
    const text = try p.readManifestText();
    defer p.gpa.free(text);
    var dir = try std.Io.Dir.cwd().openDir(p.io, p.path, .{});
    defer dir.close(p.io);
    const zon = dir.readFileAlloc(p.io, "build.zig.zon", p.gpa, .limited(1024 * 1024)) catch |e| switch (e) {
        error.FileNotFound => null,
        else => return e,
    };
    defer if (zon) |z| p.gpa.free(z);
    if (zon) |z| if (!packages.readable(z)) return error.Unreadable;
    const without_dep = if (zon) |z| try packages.withoutDependency(p.gpa, z, name) else null;
    defer if (without_dep) |w| p.gpa.free(w);
    const new = try packages.withoutPackage(p.gpa, text, name);
    defer if (new) |n| p.gpa.free(n);
    // Both read and checked before either is written; the second failing
    // puts the first back.
    var m: ?Manifest = if (new) |n| try Manifest.load(p.gpa, n, null) else null;
    errdefer if (m) |*mm| mm.deinit();
    // Another entry still on that dependency: build.zig.zon keeps it.
    const still = if (m) |mm| for (mm.packages) |pk| {
        if (std.mem.eql(u8, pk.dep, name)) break true;
    } else false else false;
    const without = if (still) null else without_dep;
    if (new) |n| try writeAtomic(p.io, p.path, "zui.zon", n);
    if (without) |w| writeZon(p.io, p.path, w) catch |e| {
        if (new != null) writeAtomic(p.io, p.path, "zui.zon", text) catch |e2| log.warn("zui.zon not put back: {t}", .{e2});
        return e;
    };
    if (m) |mm| {
        p.manifest.deinit();
        p.manifest = mm;
        m = null;
    }
}

/// Test-only: the next `build.zig.zon` write fails.
pub var test_fail_build_zon = false;

fn writeZon(io: std.Io, path: []const u8, bytes: []const u8) !void {
    if (@import("builtin").is_test and test_fail_build_zon) return error.AccessDenied;
    try writeAtomic(io, path, "build.zig.zon", bytes);
}

fn readManifestText(p: *Project) ![]u8 {
    var dir = try std.Io.Dir.cwd().openDir(p.io, p.path, .{});
    defer dir.close(p.io);
    return dir.readFileAlloc(p.io, "zui.zon", p.gpa, .limited(Manifest.max_bytes));
}

/// `text` as the manifest: read (refused: nothing changes), written,
/// then taken.
fn replaceManifest(p: *Project, text: []const u8) !void {
    var m = try Manifest.load(p.gpa, text, null);
    errdefer m.deinit();
    try writeAtomic(p.io, p.path, "zui.zon", text);
    p.manifest.deinit();
    p.manifest = m;
}

/// Replaces the stored layout text with `text`.
pub fn setLayout(p: *Project, text: []const u8) !void {
    p.state.value.layout.clearRetainingCapacity();
    try p.state.value.layout.appendSlice(p.gpa, text);
}

const testing = std.testing;

/// Test-only: the manifest `testProject` writes.
pub const manifest_text =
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

test "the project's own Zig is written to its manifest, which reads it back" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    {
        var p = try open(testing.allocator, testing.io, path, null);
        defer p.close();
        try p.setZig("/opt/zig/zig");
    }
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    try testing.expectEqualStrings("/opt/zig/zig", p.manifest.zig.?);
    try p.setZig("");
    var b2: [512]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, try t.dir.readFile(testing.io, "zui.zon", &b2), ".zig") == null);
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

test "a manifest past the read limit says so when opening" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    const big = try testing.allocator.alloc(u8, Manifest.max_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, ' ');
    try t.dir.writeFile(testing.io, .{ .sub_path = "zui.zon", .data = big });
    var p: Manifest.Problem = .{};
    defer p.deinit();
    try testing.expectError(error.TooLarge, open(testing.allocator, testing.io, path, &p));
    try testing.expectEqual(1, p.diag.errors.len);
}

test "a state.json that is a link isn't read or written through" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    const theirs = "{\"version\": 1, \"value\": {\"shown\": 0, \"open\": [{\"screen\": \"x\", \"zoom\": 3}]}}";
    try t.dir.writeFile(testing.io, .{ .sub_path = "theirs.json", .data = theirs });
    try t.dir.createDirPath(testing.io, state_dir);
    try t.dir.symLink(testing.io, "../theirs.json", state_dir ++ "/" ++ state_file, .{});
    {
        var p = try open(testing.allocator, testing.io, path, null);
        defer p.close();
        try testing.expect(p.state.read_only);
        try testing.expectEqual(1, (try p.shownView()).zoom);
    }
    var b2: [128]u8 = undefined;
    try testing.expectEqualStrings(theirs, try t.dir.readFile(testing.io, "theirs.json", &b2));
}

test "a .zui-studio that is a link or a file is never followed: the defaults, never written" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    // Elsewhere, a state file and a folder the link points to.
    try t.dir.createDirPath(testing.io, "elsewhere");
    const theirs = "{\"version\": 1, \"value\": {\"layout\": 7";
    try t.dir.writeFile(testing.io, .{ .sub_path = "elsewhere/" ++ state_file, .data = theirs });
    try t.dir.symLink(testing.io, "elsewhere", state_dir, .{ .is_directory = true });
    {
        var p = try open(testing.allocator, testing.io, path, null);
        defer p.close();
        try testing.expect(p.state.read_only);
        try testing.expect(p.state.problem.? == .unreadable);
        (try p.shownView()).zoom = 2;
        p.state.changed(0);
    }
    var b2: [64]u8 = undefined;
    try testing.expectEqualStrings(theirs, try t.dir.readFile(testing.io, "elsewhere/" ++ state_file, &b2));
    try testing.expectEqual(1, try countIn(&t, "elsewhere"));
    // A file in its place: the same.
    try t.dir.deleteFile(testing.io, state_dir);
    try t.dir.writeFile(testing.io, .{ .sub_path = state_dir, .data = "not a folder" });
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    try testing.expect(p.state.read_only);
}

test "a .zui-studio swapped for a link while open isn't written through" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    try t.dir.createDirPath(testing.io, "elsewhere");
    var p = try open(testing.allocator, testing.io, path, null);
    try t.dir.symLink(testing.io, "elsewhere", state_dir, .{ .is_directory = true });
    (try p.shownView()).zoom = 2;
    p.state.changed(0);
    p.close();
    try testing.expectEqual(0, try countIn(&t, "elsewhere"));
}

fn countIn(t: *std.testing.TmpDir, sub: []const u8) !usize {
    var d = try t.dir.openDir(testing.io, sub, .{ .iterate = true });
    defer d.close(testing.io);
    var it = d.iterate();
    var n: usize = 0;
    while (try it.next(testing.io)) |_| n += 1;
    return n;
}

test "a Zig path the manifest couldn't read back isn't saved; empty still clears it" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    const long = try testing.allocator.alloc(u8, Manifest.max_path + 1);
    defer testing.allocator.free(long);
    @memset(long, 'a');
    try testing.expectError(error.Invalid, p.setZig(long));
    try testing.expect(p.manifest.zig == null);
    var b2: [512]u8 = undefined;
    try testing.expectEqualStrings(manifest_text, try t.dir.readFile(testing.io, "zui.zon", &b2));
    try testing.expectError(error.Invalid, p.setZig("bad\x01"));
    try p.setZig("/opt/zig/zig");
    try p.setZig("");
    try testing.expect(p.manifest.zig == null);
    // The project still opens.
    var again = try open(testing.allocator, testing.io, path, null);
    again.close();
}

test "a package removal whose build.zig.zon can't be written leaves both files as they were" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    const named = ".{ .format = 1, .id = \"org.example.notes\", .name = \"Notes\", .windows = .{ .main = .{ .screen = \"screens/main.zon\" } }, .packages = .{.{ .dep = \"greet\", .module = \"greet\" }} }\n";
    try t.dir.writeFile(testing.io, .{ .sub_path = "zui.zon", .data = named });
    const zon = ".{ .name = .notes, .dependencies = .{ .greet = .{ .path = \"g\" } } }\n";
    try t.dir.writeFile(testing.io, .{ .sub_path = "build.zig.zon", .data = zon });
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    test_fail_build_zon = true;
    defer test_fail_build_zon = false;
    try testing.expectError(error.AccessDenied, p.removePackage("greet"));
    var b2: [512]u8 = undefined;
    try testing.expectEqualStrings(named, try t.dir.readFile(testing.io, "zui.zon", &b2));
    try testing.expectEqualStrings(zon, try t.dir.readFile(testing.io, "build.zig.zon", &b2));
    try testing.expectEqual(@as(usize, 1), p.manifest.packages.len);
    test_fail_build_zon = false;
    try p.removePackage("greet");
    try testing.expectEqual(@as(usize, 0), p.manifest.packages.len);
}

test "a package removed keeps its dependency while another entry still uses it" {
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var buf: [128]u8 = undefined;
    const path = try testProject(&t, &buf);
    const named = ".{ .format = 1, .id = \"org.example.notes\", .name = \"Notes\", .windows = .{ .main = .{ .screen = \"screens/main.zon\" } }, .packages = .{ .{ .dep = \"greet\", .module = \"greet\" }, .{ .dep = \"greet\", .module = \"greet2\" } } }\n";
    try t.dir.writeFile(testing.io, .{ .sub_path = "zui.zon", .data = named });
    const zon = ".{ .name = .notes, .dependencies = .{ .greet = .{ .path = \"g\" } } }\n";
    try t.dir.writeFile(testing.io, .{ .sub_path = "build.zig.zon", .data = zon });
    var p = try open(testing.allocator, testing.io, path, null);
    defer p.close();
    try p.removePackage("greet");
    try testing.expectEqual(@as(usize, 1), p.manifest.packages.len);
    var b2: [512]u8 = undefined;
    try testing.expectEqualStrings(zon, try t.dir.readFile(testing.io, "build.zig.zon", &b2));
}
