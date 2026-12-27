//! The Zig toolchain the studio builds projects with: found on `PATH` or
//! in the usual places (`~/.local/bin`, `~/zig*`, `~/.zvm/bin`,
//! `/usr/local/bin`, `/opt/zig*`), or the path a person chose (for all
//! projects in the studio's settings, for one in its manifest's `.zig`,
//! which wins), checked by running `zig version` through
//! `zui.Sources.spawn` (never on the frame thread's time: a `Probe` is
//! polled each frame, a `zig version` that hangs stopped after
//! `Probe.limit_ms`) against the Zig zui needs, 0.17, and the project's
//! `minimum_zig_version`. Every problem has its words (`Found.say`). No
//! UI here.

const std = @import("std");
const zui = @import("zui");
const Sources = zui.Sources;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.toolchain);

/// The Zig zui needs: 0.17.x.
pub const needed: std.SemanticVersion = .{ .major = 0, .minor = 17, .patch = 0 };

/// The most bytes of `zig version`'s output read.
pub const max_output = 256;
/// The most places looked at.
pub const max_candidates = 64;

/// Where to look, from the environment (tests give a fake tree).
pub const Places = struct {
    /// `PATH`'s value.
    path: []const u8 = "",
    /// The home folder; null: none.
    home: ?[]const u8 = null,
    /// Put before `/usr/local/bin` and `/opt` (a test's fake root).
    root: []const u8 = "",
};

/// What's wrong with a Zig, if anything.
pub const Problem = union(enum) {
    /// None found anywhere, or the chosen path isn't there.
    not_found,
    /// There, but not a program the studio may run.
    not_executable,
    /// It started but couldn't be run (exit status).
    failed: u8,
    /// `zig version` printed nothing.
    no_version,
    /// It printed something that isn't a version.
    garbage,
    /// It is another Zig than zui needs.
    wrong_version,
    /// Older than the project's `minimum_zig_version`.
    older_than_project: std.SemanticVersion,
    /// `zig version` didn't answer within the limit: stopped.
    hung,
    /// Not the program allowed (another file now, or other contents):
    /// not run.
    changed,
};

/// A Zig looked at: its path (owned by the probe), its version when it
/// printed one, and what's wrong with it, if anything.
pub const Found = struct {
    path: []const u8 = "",
    version: ?std.SemanticVersion = null,
    problem: ?Problem = null,

    /// Usable: zig 0.17, no older than the project asks.
    pub fn ok(f: Found) bool {
        return f.problem == null;
    }

    /// In words, for the preferences and the Build panel.
    pub fn say(f: Found, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const p = f.problem orelse return w.print("Zig {f} at {s}.", .{ f.version.?, f.path });
        switch (p) {
            .not_found => if (f.path.len == 0)
                try w.writeAll("No Zig found on PATH or in the usual places: install Zig 0.17 or choose its path.")
            else
                try w.print("There's no Zig at “{s}”.", .{f.path}),
            .not_executable => try w.print("“{s}” isn't a program zui Studio may run.", .{f.path}),
            .failed => |code| try w.print("“{s}” failed to run (exit status {d}).", .{ f.path, code }),
            .no_version => try w.print("“{s}” printed no version: is it Zig?", .{f.path}),
            .garbage => try w.print("“{s}” printed something that isn't a version: is it Zig?", .{f.path}),
            .wrong_version => try w.print("“{s}” is Zig {f}; zui needs 0.17.", .{ f.path, f.version.? }),
            .older_than_project => |min| try w.print("“{s}” is Zig {f}; the project asks for {f} or newer.", .{ f.path, f.version.?, min }),
            .hung => try w.print("“{s}” didn't answer “zig version” within {d} seconds, so it was stopped.", .{ f.path, Probe.default_limit_ms / 1000 }),
            .changed => try w.print("“{s}” changed since it was allowed, so it wasn't run.", .{f.path}),
        }
    }
};

/// Every place a `zig` may be, in the order looked at, that holds a
/// file named `zig`: `PATH`'s folders, `~/.local/bin`, `~/zig*` (newest
/// name first), `~/.zvm/bin`, `/usr/local/bin`, `/opt/zig*`. Paths
/// owned by `gpa`, each once.
pub fn candidates(gpa: Allocator, io: std.Io, places: Places) error{OutOfMemory}!std.ArrayList([]u8) {
    var out: std.ArrayList([]u8) = .empty;
    errdefer freeAll(gpa, &out);
    var dirs = std.mem.tokenizeScalar(u8, places.path, ':');
    while (dirs.next()) |d| try addIn(gpa, io, &out, &.{d});
    if (places.home) |home| {
        try addIn(gpa, io, &out, &.{ home, "/.local/bin" });
        try addGlob(gpa, io, &out, home);
        try addIn(gpa, io, &out, &.{ home, "/.zvm/bin" });
    }
    try addIn(gpa, io, &out, &.{ places.root, "/usr/local/bin" });
    const opt = try std.fmt.allocPrint(gpa, "{s}/opt", .{places.root});
    defer gpa.free(opt);
    try addGlob(gpa, io, &out, opt);
    return out;
}

/// Frees `candidates`' list and its paths.
pub fn freeAll(gpa: Allocator, l: *std.ArrayList([]u8)) void {
    for (l.items) |p| gpa.free(p);
    l.deinit(gpa);
}

/// `<parts>/zig`, when a file is there and not already listed.
fn addIn(gpa: Allocator, io: std.Io, out: *std.ArrayList([]u8), parts: []const []const u8) !void {
    if (out.items.len >= max_candidates) return;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (parts) |p| w.writeAll(p) catch return;
    w.writeAll("/zig") catch return;
    const p = w.buffered();
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return;
    if (st.kind != .file) return;
    for (out.items) |q| if (std.mem.eql(u8, q, p)) return;
    try out.append(gpa, try gpa.dupe(u8, p));
}

/// `<dir>/zig*/zig`, the names newest first (by their text, descending:
/// `zig-0.17.0` before `zig-0.16.0`).
fn addGlob(gpa: Allocator, io: std.Io, out: *std.ArrayList([]u8), dir: []const u8) !void {
    var d = std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return;
    defer d.close(io);
    var names: std.ArrayList([]u8) = .empty;
    defer freeAll(gpa, &names);
    var it = d.iterate();
    while (it.next(io) catch null) |e| {
        if (names.items.len >= max_candidates) break;
        if (e.kind != .directory or !std.mem.startsWith(u8, e.name, "zig")) continue;
        try names.append(gpa, try gpa.dupe(u8, e.name));
    }
    std.mem.sort([]u8, names.items, {}, struct {
        fn newer(_: void, a: []u8, b: []u8) bool {
            return std.mem.order(u8, a, b) == .gt;
        }
    }.newer);
    for (names.items) |n| try addIn(gpa, io, out, &.{ dir, "/", n });
}

/// Whether `v` is a Zig zui can use for a project asking `minimum`.
pub fn check(v: std.SemanticVersion, minimum: ?std.SemanticVersion) ?Problem {
    if (v.major != needed.major or v.minor != needed.minor) return .wrong_version;
    if (minimum) |m| if (v.order(m) == .lt) return .{ .older_than_project = m };
    return null;
}

/// `zig version`'s output read: its first line a version, else what's wrong.
pub fn parseOutput(out: []const u8) union(enum) { version: std.SemanticVersion, problem: Problem } {
    const line = std.mem.trim(u8, std.mem.sliceTo(out, '\n'), " \t\r");
    if (line.len == 0) return .{ .problem = .no_version };
    return .{ .version = std.SemanticVersion.parse(line) catch return .{ .problem = .garbage } };
}

/// A project's `minimum_zig_version` as written, from its
/// `build.zig.zon`'s bytes (untrusted; the text borrows them): null when
/// it names none or it isn't a version of at most `max_minimum` bytes.
pub fn minimumOf(zon: []const u8) ?[]const u8 {
    // ponytail: a text search for the field, not a parse (a
    // `build.zig.zon` holds enum literals and hashes ZON's parser takes
    // fine, but this is all the studio needs of it); a comment naming the
    // field before it would be read.
    const key = ".minimum_zig_version";
    const at = std.mem.indexOf(u8, zon, key) orelse return null;
    const rest = zon[at + key.len ..];
    const q = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    if (std.mem.indexOfNone(u8, rest[0..q], " \t\r\n=") != null) return null;
    const end = std.mem.indexOfScalarPos(u8, rest, q + 1, '"') orelse return null;
    const text = rest[q + 1 .. end];
    if (text.len > max_minimum) return null;
    _ = std.SemanticVersion.parse(text) catch return null;
    return text;
}

/// A minimum version's longest text.
pub const max_minimum = 64;

/// A project's `.zig` (untrusted: a cloned project's) as a whole path:
/// a relative one from the project's canonical folder `dir`, an absolute
/// one as it is. A bare name (no `/`) is never looked up on `PATH`:
/// `NotAPath`.
pub fn projectZigPath(buf: []u8, dir: []const u8, value: []const u8) error{ NotAPath, NameTooLong }![]const u8 {
    if (std.mem.indexOfScalar(u8, value, '/') == null) return error.NotAPath;
    if (std.fs.path.isAbsolute(value)) return value;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ dir, value }) catch error.NameTooLong;
}

/// A program as it was allowed: the file its path leads to and a
/// SHA-256 of its contents.
pub const Pin = struct {
    real_buf: [std.fs.max_path_bytes]u8 = undefined,
    real_len: usize = 0,
    sha: [32]u8 = undefined,
    /// `pinOpen`'s: the file hashed, still open (inherited by children),
    /// and `/proc/self/fd/<fd>`, the path that runs that very file.
    fd: i32 = -1,
    exec_buf: [32]u8 = undefined,
    exec_len: usize = 0,

    /// The file the path led to, made whole.
    pub fn real(p: *const Pin) []const u8 {
        return p.real_buf[0..p.real_len];
    }

    /// The same file (by its path) with the same contents.
    pub fn eql(a: *const Pin, b: *const Pin) bool {
        return std.mem.eql(u8, a.real(), b.real()) and std.mem.eql(u8, &a.sha, &b.sha);
    }

    /// What to run: the file that was hashed, whatever its path holds
    /// now (`pinOpen`'s), else its path.
    pub fn execPath(p: *const Pin) []const u8 {
        return if (p.fd >= 0) p.exec_buf[0..p.exec_len] else p.real();
    }

    /// Lets go of `pinOpen`'s file (once what runs it has started).
    pub fn close(p: *Pin) void {
        if (p.fd >= 0) _ = std.os.linux.close(p.fd);
        p.fd = -1;
    }
};

/// `pinOf`, its file kept open to be run as the very file hashed
/// (`execPath`: a rename over its path after the check doesn't change
/// what runs); `close` it once started.
// ponytail: the fd is open without close-on-exec so the job's shell can
// exec it; a writer of the file itself (not its folder) can still change
// it in place between the hash and the exec.
pub fn pinOpen(io: std.Io, path: []const u8) ?Pin {
    _ = io;
    const linux = std.os.linux;
    var pin: Pin = .{};
    var zb: [std.fs.max_path_bytes + 1]u8 = undefined;
    if (path.len >= zb.len) return null;
    @memcpy(zb[0..path.len], path);
    zb[path.len] = 0;
    const rc = linux.open(zb[0..path.len :0], .{ .ACCMODE = .RDONLY }, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    pin.fd = @intCast(rc);
    // Its whole path from the open file (what `pinOf` records).
    var pb: [32]u8 = undefined;
    const proc = std.fmt.bufPrintSentinel(&pb, "/proc/self/fd/{d}", .{pin.fd}, 0) catch unreachable;
    const n = linux.readlink(proc, &pin.real_buf, pin.real_buf.len);
    if (linux.errno(n) != .SUCCESS or n >= pin.real_buf.len) {
        pin.close();
        return null;
    }
    pin.real_len = n;
    @memcpy(pin.exec_buf[0..proc.len], proc);
    pin.exec_len = proc.len;
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [64 * 1024]u8 = undefined;
    var off: u64 = 0;
    while (true) {
        const r = linux.pread(pin.fd, &buf, buf.len, @intCast(off));
        if (linux.errno(r) != .SUCCESS) {
            pin.close();
            return null;
        }
        if (r == 0) break;
        h.update(buf[0..r]);
        off += r;
    }
    h.final(&pin.sha);
    return pin;
}

/// The program at `path` pinned: the file it leads to, its contents
/// hashed; null when it doesn't read.
// ponytail: hashed on the frame thread each time a project's Zig is
// checked or run (a Zig is ~170 MB: a fraction of a second); off it with
// a background task once zui's (`zui.Task`, newer than v0.15.0) is here.
pub fn pinOf(io: std.Io, path: []const u8) ?Pin {
    var pin: Pin = .{};
    pin.real_len = std.Io.Dir.cwd().realPathFile(io, path, &pin.real_buf) catch return null;
    var file = std.Io.Dir.cwd().openFile(io, pin.real(), .{}) catch return null;
    defer file.close(io);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = file.readStreaming(io, &.{&buf}) catch |e| switch (e) {
            error.EndOfStream => break,
            else => return null,
        };
        if (n == 0) break;
        h.update(buf[0..n]);
    }
    h.final(&pin.sha);
    return pin;
}

/// Which Zig to look at: the project's choice wins over the studio's,
/// either over what's found.
pub const Choice = struct {
    project: ?[]const u8 = null,
    global: ?[]const u8 = null,

    /// The chosen path, if any (an empty one is no choice).
    pub fn path(c: Choice) ?[]const u8 {
        if (c.project) |p| if (p.len > 0) return p;
        if (c.global) |p| if (p.len > 0) return p;
        return null;
    }
};

/// Looks at Zigs in turn, `zig version` through `Sources.spawn`, until
/// one is usable or none is left: `result` then. `poll` each frame.
pub const Probe = struct {
    gpa: Allocator,
    /// Left to look at, the first first (owned).
    queue: std.ArrayList([]u8) = .empty,
    next: usize = 0,
    /// The project's `minimum_zig_version`, read from its own copy of
    /// the text (`minimum_buf`).
    minimum: ?std.SemanticVersion = null,
    minimum_buf: [max_minimum]u8 = undefined,
    proc: ?Sources.Process = null,
    started_ms: i64 = 0,
    out: [max_output]u8 = undefined,
    out_len: usize = 0,
    /// The first problem met, shown when none is usable.
    first: ?Found = null,
    /// What was found; null while looking.
    result: ?Found = null,
    /// `zig version` stopped after this long.
    limit_ms: u32 = default_limit_ms,
    /// Bumped each time `result` changes.
    generation: u32 = 0,
    /// The program the chosen path must still be (a project's Zig as
    /// allowed): checked just before it runs.
    pin: ?Pin = null,

    /// How long `zig version` may take before it is stopped.
    pub const default_limit_ms = 3000;

    /// A probe that has looked at nothing yet.
    pub fn init(gpa: Allocator) Probe {
        return .{ .gpa = gpa };
    }

    /// Starts over on `choice`, else on what `places` holds. What ran
    /// before is stopped.
    pub fn start(p: *Probe, s: ?*Sources, io: std.Io, choice: Choice, places: Places, minimum_text: ?[]const u8) error{OutOfMemory}!void {
        return p.startPinned(s, io, choice, places, minimum_text, null);
    }

    /// `start`, the chosen path checked to be `pin`'s program first.
    pub fn startPinned(p: *Probe, s: ?*Sources, io: std.Io, choice: Choice, places: Places, minimum_text: ?[]const u8, pin: ?Pin) error{OutOfMemory}!void {
        p.pin = if (choice.path() != null) pin else null;
        p.stop(s);
        freeAll(p.gpa, &p.queue);
        p.queue = .empty;
        p.next = 0;
        p.first = null;
        p.result = null;
        p.minimum = null;
        if (minimum_text) |t| if (t.len <= max_minimum) {
            @memcpy(p.minimum_buf[0..t.len], t);
            p.minimum = std.SemanticVersion.parse(p.minimum_buf[0..t.len]) catch null;
        };
        p.generation +%= 1;
        if (choice.path()) |c| {
            try p.queue.append(p.gpa, try p.gpa.dupe(u8, c));
        } else p.queue = try candidates(p.gpa, io, places);
        if (p.queue.items.len == 0) p.finish(.{ .problem = .not_found });
    }

    /// Stops what runs.
    pub fn stop(p: *Probe, s: ?*Sources) void {
        if (p.proc) |proc| if (s) |src| src.kill(proc);
        p.proc = null;
    }

    /// Stops a `zig version` still running (through `s`) and frees what it kept.
    pub fn deinit(p: *Probe, s: ?*Sources) void {
        p.stop(s);
        freeAll(p.gpa, &p.queue);
        p.* = undefined;
    }

    /// Whether it is still looking.
    pub fn busy(p: *const Probe) bool {
        return p.result == null;
    }

    /// The usable Zig to run, checked again now: a pinned one as the very
    /// file checked (`Pin.execPath`, never a path that may have changed)
    /// only while it is still the program allowed; `buf` holds it, `close`d
    /// once what runs it started. Null: don't run it.
    /// Everything that runs Zig asks this first.
    pub fn usableVerified(p: *const Probe, io: std.Io, buf: *Pin) ?[]const u8 {
        buf.* = .{};
        const path = p.usable() orelse return null;
        const want = if (p.pin) |*w| w else return path;
        buf.* = pinOpen(io, path) orelse return null;
        if (!buf.eql(want)) {
            buf.close();
            return null;
        }
        return buf.execPath();
    }

    /// The usable Zig's path, if one was found (not checked again: `usableVerified` before running it).
    pub fn usable(p: *const Probe) ?[]const u8 {
        const r = p.result orelse return null;
        return if (r.ok()) r.path else null;
    }

    /// One step: starts the next `zig version`, reads its output, takes
    /// its exit (from `exits`, a frame's), stops it past the limit.
    /// Returns when the frame should look again (ms), null when done.
    pub fn poll(p: *Probe, s: *Sources, io: std.Io, now_ms: i64, exits: []const Sources.Exit) ?i64 {
        while (p.result == null) {
            if (p.proc == null) {
                if (p.next >= p.queue.items.len) {
                    p.finish(p.first orelse .{ .problem = .not_found });
                    break;
                }
                const path = p.queue.items[p.next];
                p.next += 1;
                if (std.Io.Dir.cwd().statFile(io, path, .{})) |st| {
                    if (st.kind != .file or st.permissions.toMode() & 0o111 == 0) {
                        p.met(.{ .path = path, .problem = .not_executable });
                        continue;
                    }
                } else |_| {
                    p.met(.{ .path = path, .problem = .not_found });
                    continue;
                }
                var now: Pin = undefined;
                var run: []const u8 = path;
                if (p.pin) |*want| {
                    now = pinOf(io, path) orelse {
                        p.met(.{ .path = path, .problem = .changed });
                        continue;
                    };
                    if (!now.eql(want)) {
                        p.met(.{ .path = path, .problem = .changed });
                        continue;
                    }
                    run = now.real();
                }
                p.proc = s.spawn(io, &.{ run, "version" }, .{ .stdin = .ignore, .stderr = .ignore }) catch |e| {
                    log.info("{s} didn't start: {t}", .{ path, e });
                    p.met(.{ .path = path, .problem = .not_executable });
                    continue;
                };
                p.started_ms = now_ms;
                p.out_len = 0;
            }
            const proc = p.proc.?;
            const path = p.queue.items[p.next - 1];
            // The deadline first, then a bounded read.
            if (now_ms - p.started_ms >= p.limit_ms) {
                s.kill(proc);
                p.proc = null;
                p.met(.{ .path = path, .problem = .hung });
                continue;
            }
            if (!p.read(s, proc)) {
                s.kill(proc);
                p.proc = null;
                p.met(.{ .path = path, .problem = .garbage });
                continue;
            }
            const status: ?Sources.Status = for (exits) |e| {
                if (e.process == proc) break e.status;
            } else null;
            if (status) |st| {
                const fits = p.read(s, proc);
                s.kill(proc);
                p.proc = null;
                if (!fits) {
                    p.met(.{ .path = path, .problem = .garbage });
                    continue;
                }
                switch (st) {
                    .exited => |code| if (code != 0) {
                        p.met(.{ .path = path, .problem = .{ .failed = code } });
                        continue;
                    },
                    .signal => {
                        p.met(.{ .path = path, .problem = .{ .failed = 255 } });
                        continue;
                    },
                }
                switch (parseOutput(p.out[0..p.out_len])) {
                    .problem => |pr| p.met(.{ .path = path, .problem = pr }),
                    .version => |v| if (check(v, p.minimum)) |pr|
                        p.met(.{ .path = path, .version = v, .problem = pr })
                    else
                        p.finish(.{ .path = path, .version = v }),
                }
                continue;
            }
            return @min(50, p.started_ms + p.limit_ms - now_ms);
        }
        return null;
    }

    /// Reads its output; false when it's past `max_output` (garbage).
    fn read(p: *Probe, s: *Sources, proc: Sources.Process) bool {
        const fd = (s.pipes(proc) orelse return true).stdout;
        return !readInto(fd, &p.out, &p.out_len);
    }

    fn met(p: *Probe, f: Found) void {
        if (p.first == null) p.first = f;
    }

    fn finish(p: *Probe, f: Found) void {
        p.result = f;
        p.generation +%= 1;
    }
};

/// Reads what `fd` (nonblocking) holds now into `buf` past `len.*`, at
/// most the room left and one byte more: true when there was more than
/// fits (the output is past its bound).
pub fn readInto(fd: i32, buf: []u8, len: *usize) bool {
    if (fd < 0) return false;
    while (len.* < buf.len) {
        const n = std.posix.read(fd, buf[len.*..]) catch return false;
        if (n == 0) return false;
        len.* += n;
    }
    var one: [1]u8 = undefined;
    const n = std.posix.read(fd, &one) catch return false;
    return n > 0;
}

const testing = std.testing;

/// A fake `zig` printing `body`'s output, at `sub` in `t`.
pub fn fakeZig(t: *testing.TmpDir, sub: []const u8, body: []const u8) !void {
    if (std.fs.path.dirname(sub)) |d| try t.dir.createDirPath(testing.io, d);
    var f = try t.dir.createFile(testing.io, sub, .{ .permissions = .fromMode(0o755) });
    defer f.close(testing.io);
    var buf: [1024]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, "#!/bin/sh\n{s}\n", .{body});
    try f.writeStreamingAll(testing.io, text);
}

/// Polls `p` until it's done (a test's frames: the exits taken each turn).
pub fn settle(p: *Probe, s: *Sources) !void {
    var clock: i64 = 0;
    for (0..400) |_| {
        _ = s.tick(clock);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const h = try s.take(arena.allocator());
        if (p.poll(s, testing.io, clock, h.exits) == null) return;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
        clock += 10;
    }
    return error.TimedOut;
}

fn tmpPath(t: *testing.TmpDir, buf: []u8, sub: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}/{s}", .{ t.sub_path, sub });
}

fn said(f: Found, buf: []u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    f.say(&w) catch {};
    return w.buffered();
}

test "the places looked at: PATH, ~/.local/bin, ~/zig* newest first, ~/.zvm/bin, /usr/local/bin, /opt/zig*; only where a zig is" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    for ([_][]const u8{ "bin1/zig", "home/.local/bin/zig", "home/zig-0.16.0/zig", "home/zig-0.17.0/zig", "home/.zvm/bin/zig", "root/usr/local/bin/zig", "root/opt/zig-master/zig" }) |p| try fakeZig(&t, p, "echo 0.17.0");
    try t.dir.createDirPath(testing.io, "bin2"); // no zig there
    try t.dir.createDirPath(testing.io, "home/zig-empty");
    var b: [4][128]u8 = undefined;
    const bin1 = try tmpPath(&t, &b[0], "bin1");
    const bin2 = try tmpPath(&t, &b[1], "bin2");
    const path = try std.fmt.bufPrint(&b[2], "{s}:{s}:{s}", .{ bin2, bin1, bin1 });
    const home = try tmpPath(&t, &b[3], "home");
    var root_b: [128]u8 = undefined;
    var l = try candidates(testing.allocator, testing.io, .{ .path = path, .home = home, .root = try tmpPath(&t, &root_b, "root") });
    defer freeAll(testing.allocator, &l);
    const want = [_][]const u8{ "bin1/zig", "home/.local/bin/zig", "home/zig-0.17.0/zig", "home/zig-0.16.0/zig", "home/.zvm/bin/zig", "root/usr/local/bin/zig", "root/opt/zig-master/zig" };
    try testing.expectEqual(want.len, l.items.len);
    for (want, l.items) |wnt, got| try testing.expect(std.mem.endsWith(u8, got, wnt));
}

test "zig version read: a version, garbage, nothing; 0.17 needed, the project's minimum too" {
    try testing.expectEqual(std.SemanticVersion{ .major = 0, .minor = 17, .patch = 0 }, parseOutput("0.17.0\n").version);
    try testing.expectEqual(Problem.garbage, parseOutput("hello world\n").problem);
    try testing.expectEqual(Problem.no_version, parseOutput("\n").problem);
    try testing.expectEqual(null, check(.{ .major = 0, .minor = 17, .patch = 2 }, null));
    try testing.expectEqual(Problem.wrong_version, check(.{ .major = 0, .minor = 16, .patch = 0 }, null).?);
    try testing.expectEqual(Problem{ .older_than_project = .{ .major = 0, .minor = 17, .patch = 3 } }, check(.{ .major = 0, .minor = 17, .patch = 1 }, .{ .major = 0, .minor = 17, .patch = 3 }).?);
    try testing.expectEqualStrings("0.17.0", minimumOf(".{ .name = .x, .minimum_zig_version = \"0.17.0\", }").?);
    try testing.expectEqual(null, minimumOf(".{ .name = .x }"));
    try testing.expectEqual(null, minimumOf(".{ .minimum_zig_version = .x, \"0.1.0\" }"));
    try testing.expectEqual(null, minimumOf(".{ .minimum_zig_version = \"not\" }"));
}

test "a probe takes the first usable Zig; each problem said in words" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try fakeZig(&t, "old/zig", "echo 0.16.0");
    try fakeZig(&t, "junk/zig", "echo hello");
    try fakeZig(&t, "quiet/zig", "true");
    try fakeZig(&t, "fails/zig", "exit 3");
    try fakeZig(&t, "hangs/zig", "exec sleep 30");
    try fakeZig(&t, "good/zig", "echo 0.17.0");
    try t.dir.createDirPath(testing.io, "plain");
    try t.dir.writeFile(testing.io, .{ .sub_path = "plain/zig", .data = "not a program" });
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var p: Probe = .init(testing.allocator);
    defer p.deinit(&s);
    p.limit_ms = 200;
    var msg: [256]u8 = undefined;
    const Case = struct { sub: []const u8, words: []const u8 };
    for ([_]Case{
        .{ .sub = "old/zig", .words = "is Zig 0.16.0; zui needs 0.17." },
        .{ .sub = "junk/zig", .words = "printed something that isn't a version" },
        .{ .sub = "quiet/zig", .words = "printed no version" },
        .{ .sub = "fails/zig", .words = "failed to run (exit status 3)" },
        .{ .sub = "hangs/zig", .words = "didn't answer “zig version” within 3 seconds" },
        .{ .sub = "plain/zig", .words = "isn't a program zui Studio may run" },
        .{ .sub = "missing/zig", .words = "There's no Zig at" },
        .{ .sub = "good/zig", .words = "Zig 0.17.0 at" },
    }) |c| {
        var b: [128]u8 = undefined;
        try p.start(&s, testing.io, .{ .global = try tmpPath(&t, &b, c.sub) }, .{}, null);
        try settle(&p, &s);
        const words = said(p.result.?, &msg);
        if (std.mem.indexOf(u8, words, c.words) == null) {
            std.debug.print("{s}: {s}\n", .{ c.sub, words });
            return error.TestUnexpectedResult;
        }
    }
    // The project's minimum, then the project's own choice winning.
    var b1: [128]u8 = undefined;
    var b2: [128]u8 = undefined;
    try p.start(&s, testing.io, .{ .global = try tmpPath(&t, &b1, "good/zig") }, .{}, "0.17.1");
    try settle(&p, &s);
    try testing.expect(std.mem.indexOf(u8, said(p.result.?, &msg), "the project asks for 0.17.1 or newer") != null);
    try p.start(&s, testing.io, .{ .project = try tmpPath(&t, &b2, "good/zig"), .global = try tmpPath(&t, &b1, "old/zig") }, .{}, null);
    try settle(&p, &s);
    try testing.expect(p.usable() != null);
    // Nothing chosen and nothing found (the system's folders not looked in).
    var b3: [128]u8 = undefined;
    try p.start(&s, testing.io, .{}, .{ .root = try tmpPath(&t, &b3, "root") }, null);
    try testing.expectStringStartsWith(said(p.result.?, &msg), "No Zig found");
}

test "the project's minimum is the probe's own copy: the text it came from may be freed" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try fakeZig(&t, "good/zig", "echo 0.17.0");
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var p: Probe = .init(testing.allocator);
    defer p.deinit(&s);
    const text = try testing.allocator.dupe(u8, "0.17.1-dev.5");
    var b: [128]u8 = undefined;
    try p.start(&s, testing.io, .{ .global = try tmpPath(&t, &b, "good/zig") }, .{}, text);
    @memset(text, 'x');
    testing.allocator.free(text);
    try settle(&p, &s);
    try testing.expectEqualStrings("dev.5", p.result.?.problem.?.older_than_project.pre.?);
}

test "a zig that never stops printing is garbage, stopped at once; a poll reads a bounded amount" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try fakeZig(&t, "spews/zig", "exec yes 0.17.0");
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var p: Probe = .init(testing.allocator);
    defer p.deinit(&s);
    var b: [128]u8 = undefined;
    try p.start(&s, testing.io, .{ .global = try tmpPath(&t, &b, "spews/zig") }, .{}, null);
    try settle(&p, &s);
    try testing.expectEqual(Problem.garbage, p.result.?.problem.?);
    try testing.expect(p.proc == null);
}

test "a probe of what's found passes over the wrong versions to a usable one" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try fakeZig(&t, "a/zig", "echo 0.16.0");
    try fakeZig(&t, "b/zig", "echo 0.17.0");
    var b: [3][128]u8 = undefined;
    const path = try std.fmt.bufPrint(&b[2], "{s}:{s}", .{ try tmpPath(&t, &b[0], "a"), try tmpPath(&t, &b[1], "b") });
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var p: Probe = .init(testing.allocator);
    defer p.deinit(&s);
    var rb: [128]u8 = undefined;
    try p.start(&s, testing.io, .{}, .{ .path = path, .root = try tmpPath(&t, &rb, "root") }, null);
    try settle(&p, &s);
    try testing.expect(std.mem.endsWith(u8, p.usable().?, "b/zig"));
}

test "a pinned Zig is checked just before it runs: another file or other contents, not run" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try fakeZig(&t, "p/zig", "touch \"$(dirname \"$0\")/ran\"; echo 0.17.0");
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var p: Probe = .init(testing.allocator);
    defer p.deinit(&s);
    var b: [128]u8 = undefined;
    const path = try tmpPath(&t, &b, "p/zig");
    const pin = pinOf(testing.io, path).?;
    try p.startPinned(&s, testing.io, .{ .project = path }, .{}, null, pin);
    try settle(&p, &s);
    try testing.expect(p.usable() != null);
    try t.dir.deleteFile(testing.io, "p/ran");
    // Changed after it was pinned: the probe refuses it unrun.
    try fakeZig(&t, "p/zig", "touch \"$(dirname \"$0\")/ran\"; echo 0.17.0 # other");
    try p.startPinned(&s, testing.io, .{ .project = path }, .{}, null, pin);
    try settle(&p, &s);
    try testing.expect(p.result.?.problem.? == .changed);
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, "p/ran", .{}));
}
