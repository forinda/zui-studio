//! New Project's starter (docs/architecture.md, "Layout"): the files of a
//! project that builds and runs with a plain `zig build run`: `zui.zon`,
//! a short `build.zig` calling the generated `build/zui_project.zig`,
//! `build.zig.zon` with zui at the studio's own version, `src/main.zig`
//! (the window opened from `project` alone, and a test of its first
//! frame), `src/App.zig` (a `Msg` union and `update`), `screens/main.zon`
//! (a title and a button), `styles/app.zon`, empty `assets/` and
//! `icons/` (a `.gitkeep` each, so a clone keeps them) and a `.gitignore`.
//!
//! `create` writes them into a temporary folder beside the project's,
//! then renames it into place: a failure halfway leaves no half project.
//! A folder that isn't empty is refused unless the person chose it
//! knowing so (`Existing.add_beside`); then nothing in it is written
//! over. No UI.

const std = @import("std");
const log = std.log.scoped(.project);
const Manifest = @import("Manifest.zig");
const build_file = @import("build_file.zig");
const Allocator = std.mem.Allocator;

/// The studio's own `build.zig.zon`: the zui the starter depends on.
const studio_zon: struct {
    name: @EnumLiteral(),
    version: []const u8,
    fingerprint: u64,
    minimum_zig_version: []const u8,
    // ponytail: zui alone; another dependency of the studio's is a field here.
    dependencies: struct { z_ui: Dep },
    paths: []const []const u8,
} = @import("studio.zon");

/// A dependency as `build.zig.zon` names it by URL.
pub const Dep = struct { url: []const u8, hash: []const u8 };

/// The zui the studio is built with: the starter's.
pub const zui_dep: Dep = studio_zon.dependencies.z_ui;

/// What New Project asks.
pub const Options = struct {
    /// The app's name (`Manifest.name`'s rules).
    name: []const u8,
    /// Its id, reverse DNS (`Manifest.validAppId`).
    id: []const u8,
    zui: Dep = zui_dep,
    /// Where `PartlyInstalled` names what stayed in the folder.
    left: ?*Leftover = null,
};

/// The starter's entries left in a folder they couldn't be moved back
/// out of: their names, ", " between, cut at the buffer's end.
pub const Leftover = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,

    pub fn names(l: *const Leftover) []const u8 {
        return l.buf[0..l.len];
    }

    fn add(l: *Leftover, name: []const u8) void {
        const sep = if (l.len > 0) ", " else "";
        const room = l.buf.len - l.len;
        if (sep.len + name.len > room) return;
        @memcpy(l.buf[l.len..][0..sep.len], sep);
        @memcpy(l.buf[l.len + sep.len ..][0..name.len], name);
        l.len += sep.len + name.len;
    }
};

/// A file of the starter: its path in the project and its bytes.
pub const File = struct { path: []const u8, bytes: []const u8 };

/// The longest package name Zig takes in `build.zig.zon`.
pub const max_package_name = 32;

/// `name` as `build.zig.zon`'s `.name`: lowercase letters, digits and `_`
/// (others `_`, runs of them one), a letter first, at most 32 bytes.
pub fn packageName(buf: *[max_package_name]u8, name: []const u8) []const u8 {
    var n: usize = 0;
    for (name) |c| {
        if (n == buf.len) break;
        const l = std.ascii.toLower(c);
        if (std.ascii.isAlphanumeric(l)) {
            if (n == 0 and std.ascii.isDigit(l)) {
                @memcpy(buf[0..4], "app_");
                n = 4;
            }
            buf[n] = l;
            n += 1;
        } else if (n > 0 and buf[n - 1] != '_') {
            buf[n] = '_';
            n += 1;
        }
    }
    while (n > 0 and buf[n - 1] == '_') n -= 1;
    if (n == 0 or !std.zig.isValidId(buf[0..n])) {
        @memcpy(buf[0..3], "app");
        return buf[0..3];
    }
    return buf[0..n];
}

/// The longest folder name `folderName` makes.
pub const max_folder_name = 64;

/// A folder for a project named `name`: its letters, digits, `_`, `.`
/// and other scripts' characters kept; spaces and anything else a path
/// can't hold (or shouldn't: `/`, `\`, `:`, controls...) one `-`; none
/// leading, none trailing, no leading `.`; cut on a character at
/// `max_folder_name`. Empty when nothing is left.
pub fn folderName(buf: *[max_folder_name]u8, name: []const u8) []const u8 {
    var n: usize = 0;
    var dash = false;
    var i: usize = 0;
    while (i < name.len) {
        const c = name[i];
        const len = std.unicode.utf8ByteSequenceLength(c) catch 1;
        const whole = len > 1 and i + len <= name.len and if (std.unicode.utf8Decode(name[i..][0..len])) |cp| cp >= 0xa0 else |_| false;
        const keep = whole or std.ascii.isAlphanumeric(c) or c == '_' or (c == '.' and n > 0);
        if (!keep) {
            dash = n > 0;
            i += if (whole) len else 1;
            continue;
        }
        const step: usize = if (whole) len else 1;
        if (n + @intFromBool(dash) + step > buf.len) break;
        if (dash) {
            buf[n] = '-';
            n += 1;
            dash = false;
        }
        @memcpy(buf[n..][0..step], name[i..][0..step]);
        n += step;
        i += step;
    }
    return buf[0..n];
}

/// The longest id `idFromName` makes.
pub const max_id = 64;

/// An app id for `name`: `org.example.` and its letters and digits,
/// lowercase (`My Notes` is `org.example.mynotes`), at most `max_id`.
pub fn idFromName(buf: *[max_id]u8, name: []const u8) []const u8 {
    const prefix = "org.example.";
    @memcpy(buf[0..prefix.len], prefix);
    var n: usize = prefix.len;
    for (name) |c| {
        if (n == buf.len) break;
        if (!std.ascii.isAlphanumeric(c)) continue;
        if (n == prefix.len and std.ascii.isDigit(c)) {
            @memcpy(buf[n..][0..3], "app");
            n += 3;
        }
        buf[n] = std.ascii.toLower(c);
        n += 1;
    }
    if (n == prefix.len) {
        @memcpy(buf[n..][0..3], "app");
        n += 3;
    }
    return buf[0..n];
}

/// Why `files` or `create` refused.
pub const Error = error{
    /// The name or id isn't one (`Manifest`'s rules).
    InvalidName,
    InvalidId,
    /// The folder isn't empty and wasn't chosen knowing so.
    NotEmpty,
    /// A file of the starter is already in the folder.
    WouldOverwrite,
    /// Moving in failed, and some entries moved couldn't be moved back
    /// out: `Options.left` names them.
    PartlyInstalled,
};

/// Whether `name` is an app's name: 1 to `Manifest.max_name` bytes of
/// UTF-8, no control characters.
pub fn validName(name: []const u8) bool {
    return name.len > 0 and name.len <= Manifest.max_name and std.unicode.utf8ValidateSlice(name) and Manifest.noControls(name);
}

/// The starter's files for `opts`, in `arena`'s memory; `random` makes
/// `build.zig.zon`'s fingerprint.
pub fn files(arena: Allocator, opts: Options, random: u32) (Error || error{OutOfMemory})![]const File {
    if (!Manifest.validAppId(opts.id)) return error.InvalidId;
    if (!validName(opts.name)) return error.InvalidName;

    const m: Manifest = .{
        .arena = undefined,
        .id = opts.id,
        .name = opts.name,
        .windows = &.{.{ .name = "main", .screen = "screens/main.zon" }},
    };
    var manifest: std.Io.Writer.Allocating = .init(arena);
    m.write(&manifest.writer) catch return error.OutOfMemory;
    const generated = build_file.generate(arena, &m, .{ .screens = &.{"screens/main.zon"}, .assets = true, .icons = true, .styles = true }) catch |e| switch (e) {
        error.NameClash => unreachable, // one screen
        else => |o| return o,
    };

    var pkg_buf: [max_package_name]u8 = undefined;
    const pkg = packageName(&pkg_buf, opts.name);
    // Zig's package fingerprint: an id (not 0 or all ones) and the name's CRC.
    const id: u32 = if (random == 0 or random == 0xffffffff) 1 else random;
    const fingerprint = (@as(u64, std.hash.Crc32.hash(pkg)) << 32) | id;
    const str = std.zig.fmtString;
    const zon = try std.fmt.allocPrint(arena,
        \\.{{
        \\    .name = .{s},
        \\    .version = "0.0.0",
        \\    .fingerprint = 0x{x:0>16}, // Changing this has security and trust implications.
        \\    .minimum_zig_version = "0.17.0",
        \\    .dependencies = .{{
        \\        .z_ui = .{{
        \\            .url = "{f}",
        \\            .hash = "{f}",
        \\        }},
        \\    }},
        \\    .paths = .{{
        \\        "build.zig",
        \\        "build.zig.zon",
        \\        "zui.zon",
        \\        "build",
        \\        "src",
        \\        "screens",
        \\        "styles",
        \\        "assets",
        \\        "icons",
        \\    }},
        \\}}
        \\
    , .{ pkg, fingerprint, str(opts.zui.url), str(opts.zui.hash) });
    const build_zig = try std.fmt.allocPrint(arena,
        \\//! The app's build: `zig build run` runs it, `zig build test` tests it.
        \\//! zui, the packages and the `project` module (screens, assets, icons,
        \\//! styles, windows) come from build/zui_project.zig, which zui Studio
        \\//! writes from zui.zon; the rest of this file is yours.
        \\
        \\const std = @import("std");
        \\const zui_project = @import("build/zui_project.zig");
        \\
        \\/// The app, `zig build run`, and its tests, `zig build test`.
        \\pub fn build(b: *std.Build) void {{
        \\    const target = b.standardTargetOptions(.{{}});
        \\    const optimize = b.standardOptimizeOption(.{{}});
        \\    const exe = b.addExecutable(.{{
        \\        .name = "{s}",
        \\        .root_module = b.createModule(.{{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize }}),
        \\    }});
        \\    zui_project.add(b, exe, .{{ .target = target, .optimize = optimize }});
        \\    b.installArtifact(exe);
        \\    b.step("run", "Run the app").dependOn(&b.addRunArtifact(exe).step);
        \\    const tests = b.addRunArtifact(b.addTest(.{{ .root_module = exe.root_module }}));
        \\    b.step("test", "Run the tests").dependOn(&tests.step);
        \\}}
        \\
    , .{pkg});
    const screen = try std.fmt.allocPrint(arena,
        \\.{{ .column = .{{ .padding = .xl, .gap = .md, .children = .{{
        \\    .{{ .label = .{{ .text = "{f}", .role = .title }} }},
        \\    .{{ .button = .{{ .text = "Click me", .on_click = .clicked }} }},
        \\}} }} }}
        \\
    , .{str(opts.name)});
    const main_zig =
        \\//! Opens the main window from `project` (made from zui.zon) and runs
        \\//! the app in it.
        \\
        \\const std = @import("std");
        \\const zui = @import("zui");
        \\const project = @import("project");
        \\const App = @import("App.zig");
        \\
        \\/// Runs the app in its main window.
        \\pub fn main(init: std.process.Init) !void {
        \\    var app: App = .{};
        \\    try project.run(App, init, &app);
        \\}
        \\
        \\test "the main screen's first frame, and its button" {
        \\    const gpa = std.testing.allocator;
        \\    var ui = zui.Ui.init(gpa);
        \\    defer ui.deinit();
        \\    var styles: ?zui.Styles = null;
        \\    defer if (styles) |*s| s.deinit();
        \\    try project.setUp(&ui, &styles);
        \\    var win = try zui.headless.Window.open(gpa, 800, 600, 1);
        \\    defer win.close();
        \\    var app: App = .{};
        \\    try ui.run(std.testing.io, &win, &app, project.build(App));
        \\    const finder = zui.testing.Finder.of(&ui);
        \\    _ = try finder.one(.{ .role = .label, .label = project.name });
        \\    zui.testing.click(&win, try finder.one(.{ .role = .button, .label = "Click me" }));
        \\    try ui.run(std.testing.io, &win, &app, project.build(App));
        \\    try std.testing.expectEqual(1, app.clicks);
        \\}
        \\
    ;
    const app_zig =
        \\//! The app's state, the messages its screens send and what they do.
        \\
        \\const std = @import("std");
        \\const zui = @import("zui");
        \\
        \\const App = @This();
        \\
        \\/// The icons the screens name (`.icon = .name`): icons/*.svg.
        \\pub const icons = @import("project").icons;
        \\
        \\/// What the screens send (`.on_click = .clicked`).
        \\pub const Msg = union(enum) { clicked };
        \\
        \\clicks: u32 = 0,
        \\
        \\/// The app after `msg`.
        \\pub fn update(app: *App, f: *zui.Ui.Frame, msg: Msg) void {
        \\    _ = f;
        \\    switch (msg) {
        \\        .clicked => app.clicks += 1,
        \\    }
        \\}
        \\
    ;
    const styles =
        \\// The app's theme and named styles (zui.Styles): a screen's node takes
        \\// one by name (`.style_name = "card"`).
        \\.{ .styles = .{ .card = .{ .radius = 8, .padding = 16 } } }
        \\
    ;
    const gitignore =
        \\zig-out/
        \\.zig-cache/
        \\zig-pkg/
        \\.zui-studio/
        \\
    ;
    return arena.dupe(File, &.{
        .{ .path = "zui.zon", .bytes = manifest.written() },
        .{ .path = "build.zig", .bytes = build_zig },
        .{ .path = "build.zig.zon", .bytes = zon },
        .{ .path = build_file.path, .bytes = generated },
        .{ .path = "src/main.zig", .bytes = main_zig },
        .{ .path = "src/App.zig", .bytes = app_zig },
        .{ .path = "screens/main.zon", .bytes = screen },
        .{ .path = "styles/app.zon", .bytes = styles },
        .{ .path = "assets/.gitkeep", .bytes = "" },
        .{ .path = "icons/.gitkeep", .bytes = "" },
        .{ .path = ".gitignore", .bytes = gitignore },
    });
}

/// Whether `name` is one of the starter's top-level entries.
fn topLevel(fs: []const File, name: []const u8) bool {
    for (fs) |f| {
        const top = f.path[0 .. std.mem.indexOfScalar(u8, f.path, '/') orelse f.path.len];
        if (std.mem.eql(u8, top, name)) return true;
    }
    return false;
}

/// What to do with a folder that isn't empty.
pub const Existing = enum {
    /// Refuse it (`NotEmpty`).
    refuse,
    /// The person chose it knowing so: add the starter beside what's
    /// there, refusing if any of its entries is (`WouldOverwrite`).
    add_beside,
};

/// Whether the folder at `path` is missing or holds nothing.
pub fn isEmptyOrMissing(io: std.Io, path: []const u8) bool {
    var d = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |e| return e == error.FileNotFound;
    defer d.close(io);
    var it = d.iterate();
    return (it.next(io) catch return false) == null;
}

/// Writes the starter for `opts` as the folder `path` (made with its
/// parents when missing): into a temporary folder beside it first, then
/// renamed into place, so a failure leaves nothing, but for an entry
/// that couldn't be moved back out of a folder it was added beside:
/// `PartlyInstalled`, `opts.left` naming them.
pub fn create(gpa: Allocator, io: std.Io, path: []const u8, opts: Options, existing: Existing) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var rnd: [4]u8 = undefined;
    io.random(&rnd);
    const r = std.mem.readInt(u32, &rnd, .little);
    const fs = try files(arena, opts, r);

    const cwd = std.Io.Dir.cwd();
    const empty = isEmptyOrMissing(io, path);
    if (!empty) {
        if (existing == .refuse) return error.NotEmpty;
        var d = try cwd.openDir(io, path, .{ .iterate = true });
        defer d.close(io);
        var it = d.iterate();
        while (try it.next(io)) |e| if (topLevel(fs, e.name)) return error.WouldOverwrite;
    }

    const parent = std.fs.path.dirname(path) orelse ".";
    try cwd.createDirPath(io, parent);
    const tmp = try std.fmt.allocPrint(arena, "{s}/.{s}.new-{x}", .{ parent, std.fs.path.basename(path), r });
    try cwd.createDir(io, tmp, .default_dir);
    var moved = false;
    defer if (!moved) cwd.deleteTree(io, tmp) catch {};
    {
        var d = try cwd.openDir(io, tmp, .{});
        defer d.close(io);
        for (fs, 0..) |f, i| {
            if (@import("builtin").is_test and i == fail_at) return error.NoSpaceLeft;
            if (std.fs.path.dirname(f.path)) |sub| try d.createDirPath(io, sub);
            try d.writeFile(io, .{ .sub_path = f.path, .data = f.bytes });
        }
    }
    if (empty) {
        // An empty folder there is replaced by the one written.
        cwd.deleteDir(io, path) catch |e| switch (e) {
            error.FileNotFound => {},
            else => return e,
        };
        try std.Io.Dir.rename(cwd, tmp, cwd, path, io);
        moved = true;
        return;
    }
    // Beside what's there: each top-level entry moved in, never over one
    // made since the check; a failure moves those moved back.
    var from = try cwd.openDir(io, tmp, .{ .iterate = true });
    defer from.close(io);
    var to = try cwd.openDir(io, path, .{});
    defer to.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = from.iterate();
    while (try it.next(io)) |e| try names.append(arena, try arena.dupe(u8, e.name));
    if (@import("builtin").is_test and test_race and names.items.len > 0) {
        raced = raced_buf[0..names.getLast().len];
        @memcpy(@constCast(raced), names.getLast());
        try to.writeFile(io, .{ .sub_path = raced, .data = "theirs" });
    }
    for (names.items, 0..) |name, i| renameNoReplace(io, from, to, name) catch |e| {
        var stayed = false;
        for (names.items[0..i], 0..) |back, k| {
            const moved_back = if (@import("builtin").is_test and test_fail_back and k == 0)
                error.AccessDenied
            else
                std.Io.Dir.rename(to, back, from, back, io);
            moved_back catch |b| {
                log.warn("{s} not moved back out of the folder: {t}", .{ back, b });
                if (opts.left) |l| l.add(back);
                stayed = true;
            };
        }
        return if (stayed) error.PartlyInstalled else e;
    };
}

/// `name` moved from `from` to `to`, `WouldOverwrite` when `to` has one:
/// on Linux in one step (renameat2's RENAME_NOREPLACE).
fn renameNoReplace(io: std.Io, from: std.Io.Dir, to: std.Io.Dir, name: []const u8) !void {
    if (@import("builtin").os.tag == .linux) {
        const z = try std.posix.toPosixPath(name);
        const linux = std.os.linux;
        return switch (linux.errno(linux.renameat2(from.handle, &z, to.handle, &z, .{ .NOREPLACE = true }))) {
            .SUCCESS => {},
            .EXIST => error.WouldOverwrite,
            .ACCES, .PERM => error.AccessDenied,
            .NOSPC => error.NoSpaceLeft,
            else => |e| std.posix.unexpectedErrno(e),
        };
    }
    // ponytail: elsewhere a look then a rename, a window between them. The
    // studio runs on Linux only today (zui's Windows and macOS backends
    // aren't built); the upgrade is the system's no-replace rename,
    // renamex_np with RENAME_EXCL on macOS, MoveFileEx without
    // MOVEFILE_REPLACE_EXISTING on Windows, once it runs there.
    if (to.statFile(io, name, .{ .follow_symlinks = false })) |_| return error.WouldOverwrite else |e| if (e != error.FileNotFound) return e;
    try std.Io.Dir.rename(from, name, to, name, io);
}

/// Tests: the file `create` fails at, as a full disk would.
var fail_at: ?usize = null;
/// Tests: another program making the last entry moved after the check
/// (a file holding "theirs"), its name kept in `raced`.
pub var test_race = false;
/// Tests: the first entry moved can't be moved back out.
pub var test_fail_back = false;
var raced_buf: [64]u8 = undefined;
var raced: []const u8 = "";

const testing = std.testing;

test "a package name and an app id from a name" {
    var b: [max_package_name]u8 = undefined;
    try testing.expectEqualStrings("my_notes", packageName(&b, "My Notes!"));
    try testing.expectEqualStrings("app_2048", packageName(&b, "2048"));
    try testing.expectEqualStrings("app", packageName(&b, "!!!"));
    try testing.expectEqualStrings("app", packageName(&b, "if"));
    try testing.expectEqualStrings("a_very_long_name_that_goes_on_an", packageName(&b, "A very long name that goes on and on"));
    var ib: [max_id]u8 = undefined;
    try testing.expectEqualStrings("org.example.mynotes", idFromName(&ib, "My Notes"));
    try testing.expectEqualStrings("org.example.app2048", idFromName(&ib, "2048"));
    try testing.expectEqualStrings("org.example.app", idFromName(&ib, "\u{2014}"));
    try testing.expect(Manifest.validAppId(idFromName(&ib, "My Notes")));
    try testing.expect(Manifest.validAppId(idFromName(&ib, "2048")));
    const long: [200]u8 = @splat('x');
    try testing.expect(Manifest.validAppId(idFromName(&ib, &long)));
}

test "a name with a C1 control character isn't a name; other non-ASCII is" {
    try testing.expect(!validName("a\u{85}b"));
    try testing.expect(validName("Notizbüch ✓"));
}

test "beside what's there, an entry made meanwhile is never written over" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [256]u8 = undefined;
    try t.dir.createDirPath(testing.io, "mine");
    try t.dir.writeFile(testing.io, .{ .sub_path = "mine/notes.txt", .data = "mine" });
    const p = try tmpPath(&t, &buf, "mine");
    // Another program makes the last entry after the check, before it moves.
    test_race = true;
    defer test_race = false;
    try testing.expectError(error.WouldOverwrite, create(testing.allocator, testing.io, p, test_opts, .add_beside));
    var d = try t.dir.openDir(testing.io, "mine", .{});
    defer d.close(testing.io);
    var b2: [16]u8 = undefined;
    try testing.expectEqualStrings("theirs", try d.readFile(testing.io, raced, &b2));
    // Nothing of the starter left: what moved before went back.
    try testing.expectEqual(2, try entries(&t, "mine"));
    try testing.expectEqual(1, try entries(&t, "."));
}

test "an entry that can't be moved back out is named: the project partly there" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [256]u8 = undefined;
    try t.dir.createDirPath(testing.io, "mine");
    try t.dir.writeFile(testing.io, .{ .sub_path = "mine/notes.txt", .data = "mine" });
    const p = try tmpPath(&t, &buf, "mine");
    test_race = true;
    defer test_race = false;
    test_fail_back = true;
    defer test_fail_back = false;
    var left: Leftover = .{};
    var opts = test_opts;
    opts.left = &left;
    try testing.expectError(error.PartlyInstalled, create(testing.allocator, testing.io, p, opts, .add_beside));
    // notes.txt, theirs, and the one named.
    try testing.expectEqual(3, try entries(&t, "mine"));
    try testing.expect(left.names().len > 0);
    var d = try t.dir.openDir(testing.io, "mine", .{});
    defer d.close(testing.io);
    _ = try d.statFile(testing.io, left.names(), .{ .follow_symlinks = false });
}

test "the starter's files: a manifest that reads, a package Zig takes, the generated build file" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const fs = try files(arena.allocator(), .{ .name = "My \"Notes\"", .id = "org.example.notes" }, 0x1234);
    for ([_][]const u8{ "zui.zon", "build.zig", "build.zig.zon", "build/zui_project.zig", "src/main.zig", "src/App.zig", "screens/main.zon", "styles/app.zon", "assets/.gitkeep", "icons/.gitkeep", ".gitignore" }, fs) |want, f|
        try testing.expectEqualStrings(want, f.path);
    var m = try Manifest.load(testing.allocator, fs[0].bytes, null);
    defer m.deinit();
    try testing.expectEqualStrings("My \"Notes\"", m.name);
    try testing.expectEqualStrings("org.example.notes", m.id);
    const zon = fs[2].bytes;
    try testing.expect(std.mem.indexOf(u8, zon, zui_dep.hash) != null);
    try testing.expect(std.mem.indexOf(u8, zon, ".name = .my_notes,") != null);
    const want_fp = (@as(u64, std.hash.Crc32.hash("my_notes")) << 32) | 0x1234;
    var fp_buf: [32]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, zon, try std.fmt.bufPrint(&fp_buf, "0x{x:0>16}", .{want_fp})) != null);
    try testing.expect(std.mem.indexOf(u8, fs[6].bytes, "\"My \\\"Notes\\\"\"") != null);
    for ([_][]const u8{ "zig-out/", ".zig-cache/", ".zui-studio/" }) |ignored| try testing.expect(std.mem.indexOf(u8, fs[10].bytes, ignored) != null);
    try testing.expectError(error.InvalidId, files(arena.allocator(), .{ .name = "x", .id = "notes" }, 1));
    try testing.expectError(error.InvalidName, files(arena.allocator(), .{ .name = "", .id = "org.example.x" }, 1));
}

fn tmpPath(t: *std.testing.TmpDir, buf: []u8, sub: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}/{s}", .{ t.sub_path, sub });
}

fn entries(t: *std.testing.TmpDir, sub: []const u8) !usize {
    var d = try t.dir.openDir(testing.io, sub, .{ .iterate = true });
    defer d.close(testing.io);
    var it = d.iterate();
    var n: usize = 0;
    while (try it.next(testing.io)) |_| n += 1;
    return n;
}

const test_opts: Options = .{ .name = "Notes", .id = "org.example.notes" };

test "create writes the project, nothing left beside it" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [256]u8 = undefined;
    try create(testing.allocator, testing.io, try tmpPath(&t, &buf, "deep/notes"), test_opts, .refuse);
    _ = try t.dir.statFile(testing.io, "deep/notes/zui.zon", .{});
    _ = try t.dir.statFile(testing.io, "deep/notes/build/zui_project.zig", .{});
    try testing.expectEqual(1, try entries(&t, "deep"));
    // An empty folder is used as it is.
    try t.dir.createDirPath(testing.io, "empty");
    try create(testing.allocator, testing.io, try tmpPath(&t, &buf, "empty"), test_opts, .refuse);
    _ = try t.dir.statFile(testing.io, "empty/src/App.zig", .{});
}

test "a folder that isn't empty is refused unless chosen knowing so; nothing in it written over" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [256]u8 = undefined;
    try t.dir.createDirPath(testing.io, "mine");
    try t.dir.writeFile(testing.io, .{ .sub_path = "mine/notes.txt", .data = "mine" });
    const p = try tmpPath(&t, &buf, "mine");
    try testing.expectError(error.NotEmpty, create(testing.allocator, testing.io, p, test_opts, .refuse));
    try testing.expectEqual(1, try entries(&t, "mine"));
    try testing.expectEqual(1, try entries(&t, "."));
    try create(testing.allocator, testing.io, p, test_opts, .add_beside);
    var b2: [16]u8 = undefined;
    try testing.expectEqualStrings("mine", try t.dir.readFile(testing.io, "mine/notes.txt", &b2));
    _ = try t.dir.statFile(testing.io, "mine/zui.zon", .{});
    try testing.expectEqual(1, try entries(&t, "."));
    // A starter's file already there: nothing written.
    try t.dir.createDirPath(testing.io, "half");
    try t.dir.writeFile(testing.io, .{ .sub_path = "half/build.zig", .data = "// mine" });
    try testing.expectError(error.WouldOverwrite, create(testing.allocator, testing.io, try tmpPath(&t, &buf, "half"), test_opts, .add_beside));
    try testing.expectEqual(1, try entries(&t, "half"));
    try testing.expectEqual(2, try entries(&t, "."));
}

test "a failure halfway leaves no half project" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    var buf: [256]u8 = undefined;
    const p = try tmpPath(&t, &buf, "notes");
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(gpa: Allocator, dir: std.Io.Dir, path: []const u8) !void {
            create(gpa, testing.io, path, test_opts, .refuse) catch |e| {
                // Nothing there, no temporary folder beside it.
                var d = try dir.openDir(testing.io, ".", .{ .iterate = true });
                defer d.close(testing.io);
                var it = d.iterate();
                try testing.expectEqual(null, try it.next(testing.io));
                return e;
            };
            try dir.deleteTree(testing.io, "notes");
        }
    }.run, .{ t.dir, p });
    // The disk full after some files: the temporary folder goes too.
    for (0..4) |k| {
        fail_at = k * 3;
        defer fail_at = null;
        try testing.expectError(error.NoSpaceLeft, create(testing.allocator, testing.io, p, test_opts, .refuse));
        try testing.expectEqual(0, try entries(&t, "."));
    }
    // No permission to write beside it: the same.
    try t.dir.createDirPath(testing.io, "locked");
    var locked = try t.dir.openDir(testing.io, "locked", .{ .iterate = true });
    defer locked.close(testing.io);
    try locked.setPermissions(testing.io, .fromMode(0o500));
    defer locked.setPermissions(testing.io, .fromMode(0o700)) catch {};
    try testing.expectError(error.AccessDenied, create(testing.allocator, testing.io, try tmpPath(&t, &buf, "locked/notes"), test_opts, .refuse));
    try testing.expectEqual(0, try entries(&t, "locked"));
}

test "a folder name from a name: spaces and what a path can't hold as -, none from nothing" {
    var b: [max_folder_name]u8 = undefined;
    try testing.expectEqualStrings("My-Notes", folderName(&b, "My Notes"));
    try testing.expectEqualStrings("a-b-c", folderName(&b, "  a / b\\:c?  "));
    try testing.expectEqualStrings("Notizbüch", folderName(&b, "Notizbüch"));
    try testing.expectEqualStrings("", folderName(&b, "///"));
    try testing.expectEqualStrings("", folderName(&b, ".."));
    try testing.expectEqualStrings("x", folderName(&b, ".x"));
    try testing.expectEqualStrings("", folderName(&b, ""));
    const long: [200]u8 = @splat('x');
    try testing.expectEqual(@as(usize, max_folder_name), folderName(&b, &long).len);
    // Cut on a character.
    var many: [100]u8 = undefined;
    for (0..50) |k| @memcpy(many[2 * k ..][0..2], "é");
    try testing.expect(std.unicode.utf8ValidateSlice(folderName(&b, &many)));
}
