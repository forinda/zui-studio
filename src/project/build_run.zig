//! Build and Run: `zig build` or `zig build run` in a project's folder
//! with the chosen Zig (docs/architecture.md, "Build and Run"), a child
//! process through `zui.Sources.spawn`, polled each frame for its output
//! (stdout and stderr together, as they come, at most `max_output`
//! bytes kept) and its exit; Stop ends it and what it started (the app
//! `zig build run` runs: the job is a process group of its own). Its
//! `file:line:col: error:` lines are read out (`diagnostics`). No UI.

const std = @import("std");
const zui = @import("zui");
const toolchain = @import("toolchain.zig");
const Sources = zui.Sources;
const linux = std.os.linux;
const log = std.log.scoped(.build);

/// What's run.
pub const Kind = enum {
    build,
    run,
    /// `zig fetch --save=<name> <url>`: a package added.
    fetch,

    /// What it is, in words, as a sentence starts.
    pub fn words(k: Kind) []const u8 {
        return switch (k) {
            .build => "Build",
            .run => "Run",
            .fetch => "Adding the package",
        };
    }
};

/// The most output kept; past it the rest is dropped, said once.
pub const max_output = 1024 * 1024;
/// The most errors listed.
pub const max_diagnostics = 64;

/// The most read from each of stdout and stderr in one poll, so output
/// that never stops can't hold the frame's thread; the rest is read in
/// later polls.
pub const max_read_per_poll = 64 * 1024;

/// The line the job's shell writes first: its pid (the group's).
const pid_marker = "zui-studio-pid ";

// The shell between: into the project's folder (zui's spawn has no
// working directory), then a session of its own (`setsid` keeps the pid
// when it isn't a group leader, as a spawned child isn't), so Stop ends
// the app `zig build run` started too.
// ponytail: `cd` and a process group through `sh` and util-linux's
// `setsid`; zui's `SpawnOptions` gaining `cwd` and a process group (z-ui
// gap) replaces it. Without `setsid` nothing runs (Stop couldn't end
// what it starts): said, exit status 127.
const script =
    \\cd -- "$1" || exit 127
    \\shift
    \\command -v setsid >/dev/null 2>&1 || { echo "zui-studio: setsid wasn't found on PATH (util-linux), so nothing was run: Stop couldn't end what it starts." >&2; exit 127; }
    \\printf 'zui-studio-pid %s\n' "$$"
    \\exec setsid "$@"
;

/// One build or run.
pub const Job = struct {
    kind: Kind,
    proc: ?Sources.Process = null,
    /// The process group's id, once the shell said it.
    pid: ?i32 = null,
    /// stdout's first line, until the pid is read from it.
    head: [64]u8 = undefined,
    head_len: usize = 0,
    /// How it ended; null while it runs.
    status: ?Sources.Status = null,
    /// Stopped by the person.
    stopped: bool = false,
    cut: bool = false,

    /// Starts `zig build` (`run`: `zig build run`) in `dir` with `zig`.
    pub fn start(s: *Sources, io: std.Io, kind: Kind, zig_path: []const u8, dir: []const u8) Sources.SpawnError!Job {
        return startWith(s, io, kind, zig_path, dir, &.{});
    }

    /// `start`, `args` after `zig` in place of `build`/`build run` (a fetch's).
    pub fn startWith(s: *Sources, io: std.Io, kind: Kind, zig_path: []const u8, dir: []const u8, args: []const []const u8) Sources.SpawnError!Job {
        // A path from here, made whole: the shell runs it from `dir`.
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const zig = if (std.mem.indexOfScalar(u8, zig_path, '/') != null and !std.fs.path.isAbsolute(zig_path))
            buf[0 .. std.Io.Dir.cwd().realPathFile(io, zig_path, &buf) catch return error.SpawnFailed]
        else
            zig_path;
        var all: [12][]const u8 = undefined;
        const head = [_][]const u8{ "/bin/sh", "-c", script, "sh", dir, zig };
        @memcpy(all[0..head.len], &head);
        const rest: []const []const u8 = switch (kind) {
            .build => &.{"build"},
            .run => &.{ "build", "run" },
            .fetch => args,
        };
        if (rest.len > all.len - head.len) return error.SpawnFailed;
        @memcpy(all[head.len..][0..rest.len], rest);
        const argv = all[0 .. head.len + rest.len];
        return .{ .kind = kind, .proc = try s.spawn(io, argv, .{ .stdin = .ignore, .stdout = .pipe, .stderr = .pipe }) };
    }

    /// Whether it still runs (not ended, not stopped).
    pub fn running(j: *const Job) bool {
        return j.proc != null;
    }

    /// Reads what came into `out`, takes its exit from `exits`. Whether
    /// anything changed.
    pub fn poll(j: *Job, gpa: std.mem.Allocator, s: *Sources, exits: []const Sources.Exit, out: *std.ArrayList(u8)) bool {
        const proc = j.proc orelse return false;
        var changed = j.read(gpa, s, proc, out);
        for (exits) |e| if (e.process == proc) {
            // Bounded too: what's still in the pipes past it is left out.
            _ = j.read(gpa, s, proc, out);
            // What it left in its group ends with it (its id still the
            // group's while any member lives: never another's).
            if (j.pid) |pid| if (pid > 1) {
                _ = linux.kill(-pid, linux.SIG.KILL);
            };
            s.kill(proc);
            j.proc = null;
            j.status = e.status;
            changed = true;
        };
        return changed;
    }

    fn read(j: *Job, gpa: std.mem.Allocator, s: *Sources, proc: Sources.Process, out: *std.ArrayList(u8)) bool {
        const ps = s.pipes(proc) orelse return false;
        var got = false;
        var buf: [4096]u8 = undefined;
        for ([_]i32{ ps.stdout, ps.stderr }) |fd| {
            if (fd < 0) continue;
            var taken: usize = 0;
            while (taken < max_read_per_poll) {
                const n = std.posix.read(fd, buf[0..@min(buf.len, max_read_per_poll - taken)]) catch break;
                if (n == 0) break;
                taken += n;
                got = true;
                var bytes: []const u8 = buf[0..n];
                if (fd == ps.stdout and j.pid == null) bytes = j.takeHead(bytes);
                j.append(gpa, out, bytes);
            }
        }
        return got;
    }

    /// The pid line off the front of stdout; what's after it.
    fn takeHead(j: *Job, bytes: []const u8) []const u8 {
        const room = j.head.len - j.head_len;
        const nl = std.mem.indexOfScalar(u8, bytes, '\n');
        const take = @min(room, if (nl) |i| i + 1 else bytes.len);
        @memcpy(j.head[j.head_len..][0..take], bytes[0..take]);
        j.head_len += take;
        const line = j.head[0..j.head_len];
        if (line[line.len - 1] != '\n' and j.head_len < j.head.len) return bytes[take..];
        if (std.mem.startsWith(u8, line, pid_marker)) {
            j.pid = std.fmt.parseInt(i32, std.mem.trimEnd(u8, line[pid_marker.len..], "\n"), 10) catch 0;
            if (j.pid.? <= 1) j.pid = 0;
        } else j.pid = 0; // not ours: kept as output
        return bytes[take..];
    }

    fn append(j: *Job, gpa: std.mem.Allocator, out: *std.ArrayList(u8), bytes: []const u8) void {
        if (j.cut) return;
        const room = max_output -| out.items.len;
        out.appendSlice(gpa, bytes[0..@min(room, bytes.len)]) catch {
            j.cut = true;
            return;
        };
        if (bytes.len > room) {
            j.cut = true;
            out.appendSlice(gpa, "\n(the rest of the output left out)\n") catch {};
        }
    }

    /// Ends it and everything it started.
    pub fn stop(j: *Job, s: *Sources) void {
        const proc = j.proc orelse return;
        // Its pid read first if it's waiting in the pipe (the rest of the
        // output isn't kept).
        if (j.pid == null) if (s.pipes(proc)) |ps| if (ps.stdout >= 0) {
            var buf: [64]u8 = undefined;
            const n = std.posix.read(ps.stdout, &buf) catch 0;
            if (n > 0) _ = j.takeHead(buf[0..n]);
        };
        if (j.pid) |pid| if (pid > 1) {
            _ = linux.kill(-pid, linux.SIG.KILL);
        };
        s.kill(proc);
        j.proc = null;
        j.stopped = true;
    }

    /// How it stands, in words.
    pub fn say(j: *const Job, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const verb = switch (j.kind) {
            .build => "Building",
            .run => "Running",
            .fetch => "Fetching the package",
        };
        if (j.proc != null) return w.print("{s}…", .{verb});
        if (j.stopped) return w.writeAll("Stopped.");
        switch (j.status orelse return) {
            .exited => |code| if (code == 0)
                try w.writeAll(switch (j.kind) {
                    .build => "Built.",
                    .run => "The app ended.",
                    .fetch => "Fetched.",
                })
            else
                try w.print("{s} failed (exit status {d}).", .{ j.kind.words(), code }),
            .signal => |sig| try w.print("{s} ended by signal {d}.", .{ j.kind.words(), sig }),
        }
    }

    /// Whether it ended in failure.
    pub fn failed(j: *const Job) bool {
        if (j.stopped) return false;
        const st = j.status orelse return false;
        return switch (st) {
            .exited => |c| c != 0,
            .signal => true,
        };
    }
};

/// Whether process `pid` is gone or dead (a zombie: it writes nothing
/// more), by /proc.
pub fn gone(pid: i32) bool {
    var pb: [32]u8 = undefined;
    const path = std.fmt.bufPrint(&pb, "/proc/{d}/stat", .{pid}) catch return true;
    var buf: [512]u8 = undefined;
    const fd = std.posix.openat(std.posix.AT.FDCWD, path, .{ .ACCMODE = .RDONLY }, 0) catch return true;
    defer _ = linux.close(fd);
    const n = std.posix.read(fd, &buf) catch return true;
    const at = std.mem.lastIndexOfScalar(u8, buf[0..n], ')') orelse return true;
    if (at + 2 >= n) return true;
    return buf[at + 2] == 'Z' or buf[at + 2] == 'X';
}

/// An error Zig reported: where and what (slices of the output).
pub const Diag = struct {
    path: []const u8,
    line: u32,
    col: u32,
    message: []const u8,
};

/// The `path:line:col: error: message` lines of `output`, in order, at
/// most `out.len`.
pub fn diagnostics(output: []const u8, out: []Diag) []Diag {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        if (n >= out.len) break;
        const at = std.mem.indexOf(u8, line, ": error: ") orelse continue;
        const head = line[0..at];
        const c2 = std.mem.lastIndexOfScalar(u8, head, ':') orelse continue;
        const c1 = std.mem.lastIndexOfScalar(u8, head[0..c2], ':') orelse continue;
        const ln = std.fmt.parseInt(u32, head[c1 + 1 .. c2], 10) catch continue;
        const col = std.fmt.parseInt(u32, head[c2 + 1 ..], 10) catch continue;
        if (c1 == 0) continue;
        out[n] = .{ .path = head[0..c1], .line = ln, .col = col, .message = line[at + ": error: ".len ..] };
        n += 1;
    }
    return out[0..n];
}

const testing = std.testing;

test "errors read from Zig's output: path, line, column and message; other lines passed over" {
    const out =
        \\install
        \\+- compile exe app Debug native 1 errors
        \\src/App.zig:3:5: error: expected ';' after statement
        \\    x = 1
        \\    ^
        \\/abs/screens/main.zon:12:40: error: no field named 'colour'
        \\note: here: 1:2: error: not ours
        \\weird:x:3: error: no line
    ;
    var buf: [8]Diag = undefined;
    const d = diagnostics(out, &buf);
    try testing.expectEqual(2, d.len);
    try testing.expectEqualStrings("src/App.zig", d[0].path);
    try testing.expectEqual(3, d[0].line);
    try testing.expectEqual(5, d[0].col);
    try testing.expectEqualStrings("expected ';' after statement", d[0].message);
    try testing.expectEqualStrings("/abs/screens/main.zon", d[1].path);
}

/// Polls `j` until it ends (a test's frames).
fn settle(j: *Job, s: *Sources, out: *std.ArrayList(u8)) !void {
    var clock: i64 = 0;
    for (0..500) |_| {
        _ = s.tick(clock);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const h = try s.take(arena.allocator());
        _ = j.poll(testing.allocator, s, h.exits, out);
        if (!j.running()) return;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
        clock += 10;
    }
    return error.TimedOut;
}

test "a build in the project's folder: its output as it comes, its exit status; Stop ends what it started" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "zig",
        \\if [ "$2" = run ]; then sleep 30 & echo "child $!"; wait; fi
        \\echo "in $(basename "$(pwd)")"; echo "src/a.zig:1:2: error: no" >&2; exit 2
    );
    try t.dir.createDirPath(testing.io, "proj");
    var b: [2][128]u8 = undefined;
    const zig = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}/zig", .{t.sub_path});
    const dir = try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/proj", .{t.sub_path});
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var j = try Job.start(&s, testing.io, .build, zig, dir);
    try settle(&j, &s, &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "in proj") != null);
    try testing.expect(std.mem.indexOf(u8, out.items, "src/a.zig:1:2: error: no") != null);
    try testing.expect(std.mem.indexOf(u8, out.items, pid_marker) == null);
    try testing.expectEqual(Sources.Status{ .exited = 2 }, j.status.?);
    try testing.expect(j.failed());
    var w: [64]u8 = undefined;
    var ww: std.Io.Writer = .fixed(&w);
    try j.say(&ww);
    try testing.expectEqualStrings("Build failed (exit status 2).", ww.buffered());

    // Run starts a child; Stop ends it too.
    out.clearRetainingCapacity();
    var r = try Job.start(&s, testing.io, .run, zig, dir);
    var child: ?i32 = null;
    for (0..300) |_| {
        _ = s.tick(0);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        _ = r.poll(testing.allocator, &s, (try s.take(arena.allocator())).exits, &out);
        if (std.mem.indexOf(u8, out.items, "child ")) |at| {
            child = std.fmt.parseInt(i32, std.mem.trim(u8, out.items[at + 6 ..], "\n "), 10) catch null;
            if (child != null) break;
        }
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    }
    try testing.expect(r.pid.? > 1);
    r.stop(&s);
    try testing.expect(!r.running());
    // The child is gone (reaped by whoever adopted it).
    for (0..200) |_| {
        if (linux.errno(linux.kill(child.?, @fromBackingInt(@intCast(0)))) == .SRCH) break;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.ChildLeft;
}

test "a Zig that never stops printing: each poll reads a bounded amount, then Stop ends it" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "zig", "exec yes 'src/a.zig:1:1: error: spam'");
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var b: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&b, ".zig-cache/tmp/{s}", .{t.sub_path});
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const zig = whole[0..try t.dir.realPathFile(testing.io, "zig", &whole)];
    var j = try Job.start(&s, testing.io, .build, zig, dir);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var polls: usize = 0;
    while (polls < 40) : (polls += 1) {
        const before = out.items.len;
        _ = j.poll(testing.allocator, &s, &.{}, &out);
        try testing.expect(out.items.len - before <= 2 * max_read_per_poll + 64);
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    }
    try testing.expect(j.running());
    const pid = j.pid.?;
    j.stop(&s);
    try testing.expect(!j.running());
    for (0..200) |_| {
        _ = s.tick(0);
        if (linux.kill(pid, @fromBackingInt(@intCast(0))) != 0) break;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.StillRunning;
}

test "without setsid nothing runs: Stop couldn't end what it started, so it says why instead" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "zig", "echo ran > ran");
    try t.dir.createDirPath(testing.io, "empty");
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const zig = whole[0..try t.dir.realPathFile(testing.io, "zig", &whole)];
    var b: [2][128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&b[0], ".zig-cache/tmp/{s}", .{t.sub_path});
    var env: std.process.Environ.Map = .init(testing.allocator);
    defer env.deinit();
    try env.put("PATH", try std.fmt.bufPrint(&b[1], ".zig-cache/tmp/{s}/empty", .{t.sub_path}));
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var j: Job = .{ .kind = .build, .proc = try s.spawn(testing.io, &.{ "/bin/sh", "-c", script, "sh", dir, zig, "build" }, .{ .stdin = .ignore, .stdout = .pipe, .stderr = .pipe, .environ = &env }) };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    try settle(&j, &s, &out);
    try testing.expectEqual(Sources.Status{ .exited = 127 }, j.status.?);
    try testing.expect(std.mem.indexOf(u8, out.items, "setsid") != null);
    try testing.expectError(error.FileNotFound, t.dir.statFile(testing.io, "ran", .{}));
}

test "what a job left running in its group when it exited is ended with it" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "zig", "sleep 30 & echo \"child $!\"; exit 0");
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const zig = whole[0..try t.dir.realPathFile(testing.io, "zig", &whole)];
    var b: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&b, ".zig-cache/tmp/{s}", .{t.sub_path});
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var j = try Job.start(&s, testing.io, .run, zig, dir);
    try settle(&j, &s, &out);
    const at = std.mem.indexOf(u8, out.items, "child ").?;
    const child = try std.fmt.parseInt(i32, std.mem.trim(u8, out.items[at + 6 ..], "\n "), 10);
    for (0..200) |_| {
        if (linux.errno(linux.kill(child, @fromBackingInt(@intCast(0)))) == .SRCH) break;
        std.Io.sleep(testing.io, .fromMilliseconds(10), .awake) catch {};
    } else return error.ChildLeft;
}

test "a pinned Zig runs as the file that was checked, even when another is renamed over its path after" {
    var t = testing.tmpDir(.{ .iterate = true });
    defer t.cleanup();
    try toolchain.fakeZig(&t, "zig", "echo checked");
    try toolchain.fakeZig(&t, "other", "echo swapped");
    var whole: [std.fs.max_path_bytes]u8 = undefined;
    const zig = whole[0..try t.dir.realPathFile(testing.io, "zig", &whole)];
    var pin = toolchain.pinOpen(testing.io, zig).?;
    defer pin.close();
    try t.dir.rename("other", t.dir, "zig", testing.io);
    var b: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&b, ".zig-cache/tmp/{s}", .{t.sub_path});
    var s: Sources = .init(testing.allocator);
    defer s.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    var j = try Job.start(&s, testing.io, .build, pin.execPath(), dir);
    pin.close();
    try settle(&j, &s, &out);
    try testing.expect(std.mem.indexOf(u8, out.items, "checked") != null);
}
