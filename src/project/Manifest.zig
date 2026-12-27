//! A zui project's manifest, `zui.zon`: what the app is (its id, name,
//! icon, windows) and where its parts are (screens, styles, assets,
//! icons), the packages it imports and its build-time plugins. ZON, read
//! as zui reads its screen and styles files: untrusted, bounded in size
//! and depth before Zig's parser runs, every problem said with its line
//! and column (`Problem`, zui's). The shape is in docs/architecture.md
//! ("The manifest"). No UI here.
//!
//! The file names its `.format`; an older one is read as its own shape
//! and upgraded a step at a time to the current one (`readFile`), a
//! newer one refused (`TooNew`): the studio leaves it as it is.

const std = @import("std");
const zui = @import("zui");
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const Allocator = std.mem.Allocator;

const Manifest = @This();

/// The format this studio reads and writes.
pub const format = 1;

/// The most bytes `load` reads.
pub const max_bytes = 64 * 1024;
/// The deepest braces nest (a window's size is four deep).
pub const max_depth = 8;
/// The most errors a refused file reports.
pub const max_errors = 16;
/// The longest number, in bytes.
pub const max_number = 32;
/// The longest name, title, id or package name, in bytes.
pub const max_name = 255;
/// The longest path, in bytes.
pub const max_path = 1024;
/// The most windows, packages, plugins and URL schemes.
pub const max_windows = 64;
pub const max_packages = 256;
pub const max_plugins = 64;
pub const max_schemes = 16;
/// The imports the generated build file gives the app itself.
pub const reserved_modules = [_][]const u8{ "zui", "project" };
/// A window's sides, at most, in logical pixels.
pub const max_side = 16384;

/// A window of the app.
pub const Window = struct {
    /// Its name in the project (`.main`): a Zig identifier.
    name: []const u8,
    /// Its title; empty: the app's name.
    title: []const u8 = "",
    /// Its screen file, a path inside the project.
    screen: []const u8,
    /// Its size, logical pixels.
    size: [2]u32 = default_size,
    /// Its least size; 0 none.
    min_size: [2]u32 = .{ 0, 0 },
};

/// A window's size when the manifest names none.
pub const default_size: [2]u32 = .{ 800, 600 };

/// A package's module imported by the app: `dep` as `build.zig.zon`
/// names the dependency, `module` its module's name (a Zig identifier).
pub const Package = struct { dep: []const u8, module: []const u8 };

/// A build-time plugin: `dep`'s build function `step` run on the
/// folder `from`.
pub const Plugin = struct { dep: []const u8, step: []const u8, from: []const u8 };

arena: std.heap.ArenaAllocator,
/// The app id, reverse DNS (zui's app id rules).
id: []const u8,
/// The app's name.
name: []const u8,
/// Its icon, a path inside the project.
icon: ?[]const u8 = null,
/// Its windows, the first the main one; at least one.
windows: []const Window,
/// Folders and files inside the project.
screens: []const u8 = "screens",
styles: []const u8 = "styles/app.zon",
assets: []const u8 = "assets",
icons: []const u8 = "icons",
/// One instance a session (`Ui.singleInstance`).
single_instance: bool = false,
/// The app's own URL schemes (`Ui.url_schemes`).
url_schemes: []const []const u8 = &.{},
packages: []const Package = &.{},
plugins: []const Plugin = &.{},
/// The Zig this project builds with, overriding the studio's choice
/// (its path, absolute or from the project's folder); null: the studio's.
zig: ?[]const u8 = null,

/// Frees what `load` read.
pub fn deinit(m: *Manifest) void {
    m.arena.deinit();
    m.* = undefined;
}

/// What was wrong, and where: zui's screen files' (`path:line:column:
/// error: ...` from `fmt`). `deinit` once read.
pub const Problem = zui.builder.Problem;

/// Why `load` refused a file: past `max_bytes` `TooLarge`, braces past
/// `max_depth` `TooDeep`, a token ZON lacks `Malformed`, what ZON's
/// parser refused (an unknown field, a name twice, a wrong type)
/// `ParseZon`, a value the manifest doesn't allow `Invalid`, a newer
/// format `TooNew`; each but out of memory with a `Problem` (in place
/// of the one it held).
pub const LoadError = error{ TooLarge, TooDeep, Malformed, ParseZon, Invalid, TooNew, OutOfMemory };

/// Reads a manifest's `bytes` (untrusted).
pub fn load(gpa: Allocator, bytes: []const u8, problem: ?*Problem) LoadError!Manifest {
    var s: Session = undefined;
    var at: usize = 0;
    s.open(gpa, bytes, &at) catch |e| return refuseEarly(gpa, e, bytes, at, problem);
    defer s.close();
    const v = readFile(&.{V1}, &s.cx) catch |e| return s.refuse(e, problem);
    var m: Manifest = .{ .arena = undefined, .id = "", .name = "", .windows = &.{} };
    s.cx.fill(&m, v) catch |e| return s.refuse(e, problem);
    // What's read is written back: a file that would be past the limit
    // once written (`write` spells it out) couldn't be read again.
    var room: [256]u8 = undefined;
    var count: std.Io.Writer.Discarding = .init(&room);
    m.write(&count.writer) catch unreachable; // the discarding writer never fails
    if (count.fullCount() > max_bytes)
        return s.refuse(s.cx.fail(.root, error.Invalid, "longer than {d} KiB once written: fewer windows or shorter paths", .{max_bytes / 1024}), problem);
    m.arena = s.take();
    return m;
}

/// `TooLarge` for a file past `max_bytes` not read whole, said in
/// `problem` as `load` says it.
pub fn refuseTooLarge(gpa: Allocator, problem: ?*Problem) LoadError {
    return refuseEarly(gpa, error.TooLarge, "", 0, problem);
}

/// `err`, found before the file was parsed (at byte `at`; a file too
/// large at its start, unread), handed to `problem` with its place.
fn refuseEarly(gpa: Allocator, err: LoadError, bytes: []const u8, at: usize, problem: ?*Problem) LoadError {
    const p = problem orelse return err;
    if (err == error.OutOfMemory) return err;
    p.deinit();
    // (Every return here is an error: no `errdefer`.)
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const one = placed(arena.allocator(), err, bytes, at) catch {
        arena.deinit();
        return error.OutOfMemory;
    };
    p.* = .{ .arena = arena, .diag = .{ .errors = one } };
    return err;
}

fn placed(a: Allocator, err: LoadError, bytes: []const u8, at: usize) error{OutOfMemory}![]std.zon.parse.Diagnostics.Error {
    const msg = switch (err) {
        error.TooLarge => try std.fmt.allocPrint(a, "longer than {d} KiB", .{max_bytes / 1024}),
        error.TooDeep => try std.fmt.allocPrint(a, "braces more than {d} deep", .{max_depth}),
        else => try std.fmt.allocPrint(a, "not a manifest: only ZON's fields, strings, numbers of at most {d} bytes, true, false and null", .{max_number}),
    };
    const one = try a.alloc(std.zon.parse.Diagnostics.Error, 1);
    const end = if (err == error.TooLarge) 0 else @min(at, bytes.len);
    const line_start = if (std.mem.lastIndexOfScalar(u8, bytes[0..end], '\n')) |nl| nl + 1 else 0;
    const line_end = if (err == error.TooLarge) 0 else std.mem.indexOfScalarPos(u8, bytes, end, '\n') orelse bytes.len;
    one[0] = .{
        .msg = msg,
        .loc = .{ .line = std.mem.count(u8, bytes[0..end], "\n"), .column = end - line_start, .line_start = line_start, .line_end = line_end },
        .token = .none,
        .node_or_offset = 0,
        .notes = &.{},
    };
    return one;
}

/// Writes the manifest as `load` reads it back, the same bytes again:
/// fields in a fixed order, defaults left out.
pub fn write(m: *const Manifest, w: *std.Io.Writer) std.Io.Writer.Error!void {
    var ser: std.zon.Serializer = .{ .writer = w };
    var top = try ser.beginStruct(.{});
    try top.field("format", @as(u32, format), .{});
    try top.field("id", m.id, .{});
    try top.field("name", m.name, .{});
    if (m.icon) |icon| try top.field("icon", icon, .{});
    var windows = try top.beginStructField("windows", .{});
    for (m.windows) |win| {
        var one = try windows.beginStructField(win.name, .{});
        if (win.title.len > 0) try one.field("title", win.title, .{});
        try one.field("screen", win.screen, .{});
        if (!std.mem.eql(u32, &win.size, &default_size)) try one.field("size", win.size, .{});
        if (win.min_size[0] != 0 or win.min_size[1] != 0) try one.field("min_size", win.min_size, .{});
        try one.end();
    }
    try windows.end();
    inline for (.{ "screens", "styles", "assets", "icons" }) |name| {
        const default = comptime @field(Manifest{ .arena = undefined, .id = "", .name = "", .windows = &.{} }, name);
        if (!std.mem.eql(u8, @field(m, name), default)) try top.field(name, @field(m, name), .{});
    }
    if (m.single_instance) try top.field("single_instance", true, .{});
    if (m.url_schemes.len > 0) try top.field("url_schemes", m.url_schemes, .{});
    if (m.packages.len > 0) try top.field("packages", m.packages, .{});
    if (m.plugins.len > 0) try top.field("plugins", m.plugins, .{});
    if (m.zig) |z| try top.field("zig", z, .{});
    try top.end();
    try w.writeByte('\n');
}

/// Format 1 as the file holds it: the windows read apart (a struct of
/// them by name).
const V1 = struct {
    format: u32,
    id: []const u8,
    name: []const u8,
    icon: ?[]const u8 = null,
    windows: Zoir.Node.Index,
    screens: []const u8 = "screens",
    styles: []const u8 = "styles/app.zon",
    assets: []const u8 = "assets",
    icons: []const u8 = "icons",
    single_instance: bool = false,
    url_schemes: []const []const u8 = &.{},
    packages: []const Package = &.{},
    plugins: []const Plugin = &.{},
    zig: ?[]const u8 = null,
};

/// A window as format 1 holds it, its name the field's.
const WindowV1 = struct {
    title: []const u8 = "",
    screen: []const u8,
    size: [2]u32 = default_size,
    min_size: [2]u32 = .{ 0, 0 },
};

/// One file being read: its text, tree and the arena what's read lives
/// in, which a `Manifest` or a `Problem` takes over.
const Session = struct {
    arena: std.heap.ArenaAllocator,
    gpa: Allocator,
    ast: Ast,
    zoir: Zoir,
    cx: Cx,
    kept: bool = false,

    /// Reads `bytes` into a tree, refusing what's too big, too deep or
    /// not ZON first (where: `at`). `s` stays where it is until `close`.
    fn open(s: *Session, gpa: Allocator, bytes: []const u8, at: *usize) LoadError!void {
        if (bytes.len > max_bytes) return error.TooLarge;
        s.* = .{ .arena = .init(gpa), .gpa = gpa, .ast = undefined, .zoir = undefined, .cx = undefined };
        errdefer s.arena.deinit();
        const a = s.arena.allocator();
        const source = try a.dupeSentinel(u8, bytes, 0);
        try shallow(source, at);
        s.ast = try Ast.parse(gpa, source, .{ .mode = .zon });
        errdefer s.ast.deinit(gpa);
        s.zoir = try std.zig.ZonGen.generate(gpa, s.ast, .{});
        // Each error's place is found from the file's start: only the
        // first few, so a file of errors costs no more than one.
        var shown = s.zoir;
        shown.compile_errors = s.zoir.compile_errors[0..@min(s.zoir.compile_errors.len, max_errors)];
        s.cx = .{ .a = a, .ast = &s.ast, .zoir = shown };
    }

    /// `err`, its problem handed to `problem` (with the arena it lives in).
    fn refuse(s: *Session, err: LoadError, problem: ?*Problem) LoadError {
        if (err != error.OutOfMemory and s.cx.diag.errors.len > 0) if (problem) |p| {
            p.deinit();
            p.* = .{ .arena = s.take(), .diag = s.cx.diag };
        };
        return err;
    }

    /// The arena, now the caller's.
    fn take(s: *Session) std.heap.ArenaAllocator {
        s.kept = true;
        return s.arena;
    }

    fn close(s: *Session) void {
        s.zoir.deinit(s.gpa);
        s.ast.deinit(s.gpa);
        if (!s.kept) s.arena.deinit();
    }
};

/// Reads the file as the last of `Shapes`, the formats from 1 on in
/// order: a file of an older format read as its own shape and upgraded
/// a step at a time, each shape's `pub fn upgrade(Allocator, Prev)
/// error{OutOfMemory}!Self` taking the one before it. A format past the
/// last `TooNew`.
fn readFile(comptime Shapes: []const type, cx: *Cx) LoadError!Shapes[Shapes.len - 1] {
    const Head = struct { format: ?Zoir.Node.Index = null };
    const head = try cx.parse(Head, .root, true);
    const node = head.format orelse return cx.fail(.root, error.Invalid, "a manifest names its format: .format = {d}", .{format});
    // A literal past an i32 is a format past any there is (`shallow`
    // lets no minus through, but its sign is read all the same).
    const f: i64 = switch (node.get(&cx.zoir)) {
        .int_literal => |i| switch (i) {
            .small => |n| n,
            .big => |b| if (b.positive) std.math.maxInt(i64) else -1,
        },
        else => -1,
    };
    if (f < 1) return cx.fail(node, error.Invalid, "a format is a number from 1", .{});
    inline for (Shapes, 1..) |S, v| if (f == v) return upgradeFrom(Shapes, v - 1, cx.a, try cx.parse(S, .root, false));
    const written_as = cx.ast.tokenSlice(cx.ast.nodeMainToken(node.getAstNode(&cx.zoir)));
    return cx.fail(node, error.TooNew, "format {s} is newer than this zui Studio reads ({d}): open it with a newer one", .{ written_as, Shapes.len });
}

fn upgradeFrom(comptime Shapes: []const type, comptime i: usize, a: Allocator, v: Shapes[i]) LoadError!Shapes[Shapes.len - 1] {
    if (i + 1 == Shapes.len) return v;
    return upgradeFrom(Shapes, i + 1, a, try Shapes[i + 1].upgrade(a, v));
}

/// A step from a field's node to one inside it.
const Step = union(enum) { field: []const u8, index: usize };

/// A load's reading of the tree, and the error it found.
const Cx = struct {
    a: Allocator,
    ast: *const Ast,
    zoir: Zoir,
    diag: std.zon.parse.Diagnostics = .{ .errors = &.{} },

    /// `node` read as a `T`.
    fn parse(cx: *Cx, comptime T: type, node: Zoir.Node.Index, ignore_unknown: bool) LoadError!T {
        @setEvalBranchQuota(10_000);
        // Zig 0.17's `fromZoir` reads the root whatever its `node` says
        // (zui's styles do the same): `node` put at the root for the call.
        // (A tree with errors has no nodes: only the root is asked of it.)
        const options: std.zon.parse.FromZoirOptions = .{ .arena = cx.a, .ast = cx.ast, .zoir = &cx.zoir, .diagnostics = &cx.diag, .ignore_unknown_fields = ignore_unknown };
        if (node == .root) return std.zon.parse.fromZoir(T, options);
        const root = cx.zoir.nodes.get(0);
        cx.zoir.nodes.set(0, cx.zoir.nodes.get(@backingInt(node)));
        defer cx.zoir.nodes.set(0, root);
        return std.zon.parse.fromZoir(T, options);
    }

    /// The node `steps` lead to from the root, or the last one on the way
    /// that's there (a field left at its default).
    fn at(cx: *const Cx, steps: []const Step) Zoir.Node.Index {
        var node: Zoir.Node.Index = .root;
        for (steps) |step| {
            const next: ?Zoir.Node.Index = switch (node.get(&cx.zoir)) {
                .struct_literal => |lit| switch (step) {
                    .field => |name| for (lit.names, 0..) |n, i| {
                        if (std.mem.eql(u8, n.get(&cx.zoir), name)) break lit.vals.at(@intCast(i));
                    } else null,
                    .index => null,
                },
                .array_literal => |range| switch (step) {
                    .index => |i| if (i < range.len) range.at(@intCast(i)) else null,
                    .field => null,
                },
                else => null,
            };
            node = next orelse return node;
        }
        return node;
    }

    /// Records `err` at `node` with a message: the problem's one error.
    fn fail(cx: *Cx, node: Zoir.Node.Index, err: LoadError, comptime fmt: []const u8, args: anytype) LoadError {
        const ast_node = node.getAstNode(&cx.zoir);
        const msg = try std.fmt.allocPrint(cx.a, fmt, args);
        const one = try cx.a.alloc(std.zon.parse.Diagnostics.Error, 1);
        one[0] = .{
            .msg = msg,
            .loc = cx.ast.tokenLocation(0, cx.ast.nodeMainToken(ast_node)),
            .token = .none,
            .node_or_offset = @backingInt(ast_node),
            .notes = &.{},
        };
        cx.diag = .{ .errors = one };
        return err;
    }

    fn failAt(cx: *Cx, where: []const Step, comptime fmt: []const u8, args: anytype) LoadError {
        return cx.fail(cx.at(where), error.Invalid, fmt, args);
    }

    /// `m` from the file's `v`, every value checked.
    fn fill(cx: *Cx, m: *Manifest, v: V1) LoadError!void {
        if (!validAppId(v.id)) return cx.failAt(&.{.{ .field = "id" }}, "expected a reverse DNS app id, as \"org.example.notes\"", .{});
        try cx.text(v.name, &.{.{ .field = "name" }}, false);
        if (v.icon) |icon| try cx.path(icon, &.{.{ .field = "icon" }});
        inline for (.{ "screens", "styles", "assets", "icons" }) |name| try cx.path(@field(v, name), &.{.{ .field = name }});
        m.* = .{
            .arena = undefined,
            .id = v.id,
            .name = v.name,
            .icon = v.icon,
            .windows = try cx.windows(v.windows),
            .screens = v.screens,
            .styles = v.styles,
            .assets = v.assets,
            .icons = v.icons,
            .single_instance = v.single_instance,
            .url_schemes = v.url_schemes,
            .packages = v.packages,
            .plugins = v.plugins,
            .zig = v.zig,
        };
        if (v.zig) |z| if (z.len == 0 or z.len > max_path or !std.unicode.utf8ValidateSlice(z) or !noControls(z))
            return cx.failAt(&.{.{ .field = "zig" }}, "expected the path of a zig program", .{});
        if (v.url_schemes.len > max_schemes) return cx.failAt(&.{.{ .field = "url_schemes" }}, "more than {d} URL schemes", .{max_schemes});
        for (v.url_schemes, 0..) |scheme, i| if (!zui.portal.application.validScheme(scheme))
            return cx.failAt(&.{ .{ .field = "url_schemes" }, .{ .index = i } }, "a URL scheme is reverse DNS, as \"org.example.notes\"", .{});
        if (v.packages.len > max_packages) return cx.failAt(&.{.{ .field = "packages" }}, "more than {d} packages", .{max_packages});
        for (v.packages, 0..) |p, i| {
            try cx.dep(p.dep, &.{ .{ .field = "packages" }, .{ .index = i }, .{ .field = "dep" } });
            if (!identifier(p.module)) return cx.failAt(&.{ .{ .field = "packages" }, .{ .index = i }, .{ .field = "module" } }, "a module's name is a Zig identifier", .{});
            for (reserved_modules) |r| if (std.mem.eql(u8, p.module, r))
                return cx.failAt(&.{ .{ .field = "packages" }, .{ .index = i }, .{ .field = "module" } }, "\"{s}\" is the studio's own import: name the module otherwise", .{r});
            for (v.packages[0..i]) |q| if (std.mem.eql(u8, q.module, p.module))
                return cx.failAt(&.{ .{ .field = "packages" }, .{ .index = i } }, "module \"{s}\" imported twice", .{p.module});
        }
        if (v.plugins.len > max_plugins) return cx.failAt(&.{.{ .field = "plugins" }}, "more than {d} plugins", .{max_plugins});
        for (v.plugins, 0..) |p, i| {
            try cx.dep(p.dep, &.{ .{ .field = "plugins" }, .{ .index = i }, .{ .field = "dep" } });
            if (!identifier(p.step)) return cx.failAt(&.{ .{ .field = "plugins" }, .{ .index = i }, .{ .field = "step" } }, "a plugin's step is a Zig function's name", .{});
            try cx.path(p.from, &.{ .{ .field = "plugins" }, .{ .index = i }, .{ .field = "from" } });
        }
    }

    fn windows(cx: *Cx, node: Zoir.Node.Index) LoadError![]const Window {
        const lit = switch (node.get(&cx.zoir)) {
            .struct_literal => |l| l,
            else => return cx.fail(node, error.Invalid, "expected the windows by name: .{{ .main = .{{ .screen = \"screens/main.zon\" }} }}", .{}),
        };
        if (lit.names.len > max_windows) return cx.fail(node, error.Invalid, "more than {d} windows", .{max_windows});
        const out = try cx.a.alloc(Window, lit.names.len);
        for (lit.names, out, 0..) |n, *win, i| {
            const name = n.get(&cx.zoir);
            const at_win = [_]Step{ .{ .field = "windows" }, .{ .field = name } };
            // A name isn't a node: its window's place stands for it.
            if (!identifier(name)) return cx.failName(lit.vals.at(@intCast(i)), "a window's name is a Zig identifier", .{});
            const w = try cx.parse(WindowV1, lit.vals.at(@intCast(i)), false);
            try cx.text(w.title, &(at_win ++ [_]Step{.{ .field = "title" }}), true);
            try cx.path(w.screen, &(at_win ++ [_]Step{.{ .field = "screen" }}));
            for (w.size) |side| if (side < 1 or side > max_side)
                return cx.failAt(&(at_win ++ [_]Step{.{ .field = "size" }}), "a window's sides are 1 to {d}", .{max_side});
            for (w.min_size, w.size) |least, side| if (least > side)
                return cx.failAt(&(at_win ++ [_]Step{.{ .field = "min_size" }}), "a least size is no bigger than the size", .{});
            win.* = .{ .name = try cx.a.dupe(u8, name), .title = w.title, .screen = w.screen, .size = w.size, .min_size = w.min_size };
        }
        return out;
    }

    /// Fails at the field name before `value` (`.@"my window" = ...`).
    fn failName(cx: *Cx, value: Zoir.Node.Index, comptime fmt: []const u8, args: anytype) LoadError {
        const err = cx.fail(value, error.Invalid, fmt, args);
        if (err == error.OutOfMemory) return err;
        // The value's first token is two past its name (name, `=`).
        const first = cx.ast.firstToken(value.getAstNode(&cx.zoir));
        const e = @constCast(&cx.diag.errors[0]);
        e.loc = cx.ast.tokenLocation(0, first - 2);
        return err;
    }

    /// `s` as a name or title: 1 to `max_name` bytes of UTF-8 without
    /// control characters, C0, DEL or C1 (or empty, when `may_be_empty`).
    fn text(cx: *Cx, s: []const u8, where: []const Step, may_be_empty: bool) LoadError!void {
        if (s.len == 0 and !may_be_empty) return cx.failAt(where, "expected some text", .{});
        if (s.len > max_name) return cx.failAt(where, "longer than {d} bytes", .{max_name});
        if (!std.unicode.utf8ValidateSlice(s)) return cx.failAt(where, "not UTF-8", .{});
        if (!noControls(s)) return cx.failAt(where, "a control character in text", .{});
    }

    /// `p` as a path inside the project: relative, `/` between parts,
    /// none of them `..`, no NUL or backslash.
    fn path(cx: *Cx, p: []const u8, at_path: []const Step) LoadError!void {
        if (!insideProject(p)) return cx.failAt(at_path, "expected a path inside the project: relative, no \"..\", \"/\" between folders", .{});
    }

    /// `d` as `build.zig.zon` names a dependency.
    fn dep(cx: *Cx, d: []const u8, at_path: []const Step) LoadError!void {
        const ok = d.len > 0 and d.len <= max_name and for (d) |c| {
            if (c <= 0x20 or c >= 0x7f or c == '"' or c == '\\') break false;
        } else true;
        if (!ok) return cx.failAt(at_path, "a dependency's name, as build.zig.zon names it", .{});
    }
};

/// Whether UTF-8 `s` holds no control character: C0, DEL or C1.
pub fn noControls(s: []const u8) bool {
    var chars: std.unicode.Utf8Iterator = .{ .bytes = s, .i = 0 };
    while (chars.nextCodepoint()) |c| if (c < 0x20 or (c >= 0x7f and c <= 0x9f)) return false;
    return true;
}

/// Whether `p` is a path inside the project.
pub fn insideProject(p: []const u8) bool {
    if (p.len == 0 or p.len > max_path or p[0] == '/') return false;
    if (std.mem.indexOfAny(u8, p, "\\\x00:") != null) return false;
    var parts = std.mem.splitScalar(u8, p, '/');
    while (parts.next()) |part| if (std.mem.eql(u8, part, "..")) return false;
    return true;
}

/// Whether `s` is a Zig identifier, not a keyword or primitive.
pub fn identifier(s: []const u8) bool {
    return s.len <= max_name and std.zig.isValidId(s);
}

/// Whether `id` is an app id by zui's rule (reverse DNS).
// ponytail: zui's rule reached through `zui.paths.dirs`, which checks the
// id before anything else (an empty environment: no home, nothing
// allocated); a public `app_id.valid` in zui replaces it (z-ui gap).
pub fn validAppId(id: []const u8) bool {
    var env: std.process.Environ.Map = .init(std.heap.page_allocator);
    defer env.deinit();
    var d = zui.paths.dirs(std.heap.page_allocator, &env, id) catch |e| return e != error.InvalidAppId;
    d.deinit(std.heap.page_allocator);
    return true;
}

/// Whether `src` holds only the tokens a manifest has (by Zig's lexer):
/// `.name`s, `=`, `,`, braces at most `max_depth` deep, strings, numbers
/// of at most `max_number` bytes, `true`, `false`, `null`. What Zig's
/// parser recurses on, bounded before it runs.
// ponytail: zui's screen files have the same check (`builder/screen.zig`'s
// `shallow`), not public; this one is the manifest's own until zui
// exports it (z-ui gap).
pub fn shallow(src: [:0]const u8, at: *usize) error{ TooDeep, Malformed }!void {
    return shallowWith(src, at, false);
}

/// `shallow`, and with `signed` a `-` before a number too (the studio's
/// clipboard nodes, whose places may be negative).
pub fn shallowWith(src: [:0]const u8, at: *usize, signed: bool) error{ TooDeep, Malformed }!void {
    var tokens: std.zig.Tokenizer = .init(src);
    var depth: usize = 0;
    var after_period = false;
    while (true) {
        const t = tokens.next();
        const word = src[t.loc.start..t.loc.end];
        at.* = t.loc.start;
        switch (t.tag) {
            .eof => return,
            .l_brace => {
                depth += 1;
                if (depth > max_depth) return error.TooDeep;
            },
            .r_brace => depth -|= 1,
            .identifier => if (!after_period) {
                for ([_][]const u8{ "true", "false", "null" }) |value| {
                    if (std.mem.eql(u8, word, value)) break;
                } else return error.Malformed;
            },
            .number_literal => if (word.len > max_number) return error.Malformed,
            .minus => {
                const n = tokens.next();
                if (!signed or n.tag != .number_literal or n.loc.end - n.loc.start > max_number) return error.Malformed;
            },
            .period, .equal, .comma, .string_literal, .multiline_string_literal_line, .doc_comment, .container_doc_comment => {},
            else => return error.Malformed,
        }
        after_period = t.tag == .period;
    }
}

const testing = std.testing;

const sample =
    \\.{
    \\    .format = 1,
    \\    .id = "org.example.notes",
    \\    .name = "Notes",
    \\    .icon = "icons/app.svg",
    \\    .windows = .{
    \\        .main = .{ .title = "Notes", .screen = "screens/main.zon", .size = .{ 900, 600 }, .min_size = .{ 480, 320 } },
    \\        .settings = .{ .screen = "screens/settings.zon" },
    \\    },
    \\    .styles = "styles/notes.zon",
    \\    .single_instance = true,
    \\    .url_schemes = .{"org.example.notes"},
    \\    .packages = .{.{ .dep = "sqlite", .module = "sqlite" }},
    \\    .plugins = .{.{ .dep = "zui_markdown", .step = "markdownSet", .from = "docs" }},
    \\    .zig = "/opt/zig-0.17.0/zig",
    \\}
    \\
;

fn written(m: *const Manifest) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    try m.write(&out.writer);
    return out.toOwnedSlice();
}

test "a manifest reads as written, and writes the same bytes again" {
    var m = try load(testing.allocator, sample, null);
    defer m.deinit();
    try testing.expectEqualStrings("org.example.notes", m.id);
    try testing.expectEqualStrings("Notes", m.name);
    try testing.expectEqualStrings("icons/app.svg", m.icon.?);
    try testing.expectEqual(2, m.windows.len);
    try testing.expectEqualStrings("main", m.windows[0].name);
    try testing.expectEqual([2]u32{ 900, 600 }, m.windows[0].size);
    try testing.expectEqual([2]u32{ 480, 320 }, m.windows[0].min_size);
    try testing.expectEqualStrings("settings", m.windows[1].name);
    try testing.expectEqualStrings("", m.windows[1].title);
    try testing.expectEqual(default_size, m.windows[1].size);
    try testing.expectEqualStrings("screens", m.screens);
    try testing.expectEqualStrings("styles/notes.zon", m.styles);
    try testing.expect(m.single_instance);
    try testing.expectEqualStrings("org.example.notes", m.url_schemes[0]);
    try testing.expectEqualStrings("sqlite", m.packages[0].module);
    try testing.expectEqualStrings("markdownSet", m.plugins[0].step);
    try testing.expectEqualStrings("/opt/zig-0.17.0/zig", m.zig.?);

    const once = try written(&m);
    defer testing.allocator.free(once);
    var again = try load(testing.allocator, once, null);
    defer again.deinit();
    const twice = try written(&again);
    defer testing.allocator.free(twice);
    try testing.expectEqualStrings(once, twice);
}

test "defaults are left out when written" {
    var m: Manifest = .{
        .arena = .init(testing.allocator),
        .id = "org.example.notes",
        .name = "Notes",
        .windows = &.{.{ .name = "main", .screen = "screens/main.zon" }},
    };
    defer m.deinit();
    const out = try written(&m);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        \\.{
        \\    .format = 1,
        \\    .id = "org.example.notes",
        \\    .name = "Notes",
        \\    .windows = .{
        \\        .main = .{
        \\            .screen = "screens/main.zon",
        \\        },
        \\    },
        \\}
        \\
    , out);
    // And what loaded at its defaults leaves them out too.
    var back = try load(testing.allocator, out, null);
    defer back.deinit();
    const again = try written(&back);
    defer testing.allocator.free(again);
    try testing.expectEqualStrings(out, again);
}

/// A manifest with `id`, `windows` and `extra` (fields, one a line) in
/// a template, at format `f`.
fn doc(comptime f: []const u8, comptime id: []const u8, comptime windows: []const u8, comptime extra: []const u8) []const u8 {
    return ".{\n.format = " ++ f ++ ",\n.id = " ++ id ++ ",\n.name = \"Notes\",\n.windows = " ++ windows ++ ",\n" ++ extra ++ "}\n";
}

const good_id = "\"org.example.notes\"";
const one_window = ".{ .main = .{ .screen = \"screens/main.zon\" } }";

/// `src` refused with `err` and a problem placed within `needle`.
fn expectRefused(src: []const u8, err: LoadError, needle: []const u8) !void {
    var p: Problem = .{};
    defer p.deinit();
    try testing.expectError(err, load(testing.allocator, src, &p));
    try testing.expect(p.diag.errors.len > 0);
    const e = p.diag.errors[0];
    const at = e.loc.line_start + e.loc.column;
    const start = std.mem.indexOf(u8, src, needle).?;
    testing.expect(at >= start and at < start + needle.len) catch |x| {
        std.debug.print("{s}: at {d}, wanted {d}..{d}: {f}\n", .{ needle, at, start, start + needle.len, p.fmt("zui.zon") });
        return x;
    };
}

test "the template reads" {
    var m = try load(testing.allocator, doc("1", good_id, one_window, ""), null);
    m.deinit();
}

test "hostile manifests are refused with their line and column" {
    try expectRefused(doc("1", good_id, one_window, ".colour = 1,\n"), error.ParseZon, "colour");
    try expectRefused(doc("1", good_id, one_window, ".name = \"Again\",\n"), error.ParseZon, "name");
    try expectRefused(doc("1", "\"notes\"", one_window, ""), error.Invalid, "\"notes\"");
    try expectRefused(doc("1", "\"org.1x\"", one_window, ""), error.Invalid, "\"org.1x\"");
    try expectRefused(doc("1", "3", one_window, ""), error.ParseZon, "3");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .title = \"T\" } }", ""), error.ParseZon, ".{ .title");
    try expectRefused(doc("1", good_id, ".{}", ""), error.Invalid, ".{}");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"../x.zon\" } }", ""), error.Invalid, "\"../x.zon\"");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a/../../x.zon\" } }", ""), error.Invalid, "\"a/../../x.zon\"");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"/etc/x.zon\" } }", ""), error.Invalid, "\"/etc/x.zon\"");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"C:\\\\x.zon\" } }", ""), error.Invalid, "\"C:");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a\\x00b.zon\" } }", ""), error.Invalid, "\"a\\x00");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"\" } }", ""), error.Invalid, "\"\"");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a.zon\" }, .main = .{ .screen = \"b.zon\" } }", ""), error.ParseZon, "main");
    try expectRefused(doc("1", good_id, ".{ .@\"my window\" = .{ .screen = \"a.zon\" } }", ""), error.Invalid, "@\"my window\"");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a.zon\", .size = .{ 0, 600 } } }", ""), error.Invalid, ".{ 0, 600 }");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a.zon\", .size = .{ 900, 99999 } } }", ""), error.Invalid, ".{ 900, 99999 }");
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a.zon\", .size = .{ 400, 300 }, .min_size = .{ 500, 200 } } }", ""), error.Invalid, ".{ 500, 200 }");
    try expectRefused(doc("1", good_id, one_window, ".icon = \"icons/../../x.svg\",\n"), error.Invalid, "\"icons/../../x.svg\"");
    try expectRefused(doc("1", good_id, one_window, ".assets = \"/tmp\",\n"), error.Invalid, "\"/tmp\"");
    try expectRefused(doc("1", good_id, one_window, ".name2 = \"\",\n"), error.ParseZon, "name2");
    try expectRefused(doc("1", good_id, one_window, ".url_schemes = .{\"http\"},\n"), error.Invalid, "\"http\"");
    try expectRefused(doc("1", good_id, one_window, ".packages = .{ .{ .dep = \"a\", .module = \"m\" }, .{ .dep = \"b\", .module = \"m\" } },\n"), error.Invalid, ".{ .dep = \"b\"");
    try expectRefused(doc("1", good_id, one_window, ".packages = .{ .{ .dep = \"a\", .module = \"my-mod\" } },\n"), error.Invalid, "\"my-mod\"");
    try expectRefused(doc("1", good_id, one_window, ".packages = .{ .{ .dep = \"\", .module = \"m\" } },\n"), error.Invalid, "\"\"");
    try expectRefused(doc("1", good_id, one_window, ".plugins = .{ .{ .dep = \"p\", .step = \"set\", .from = \"../docs\" } },\n"), error.Invalid, "\"../docs\"");
    try expectRefused(doc("1", good_id, one_window, ".plugins = .{ .{ .dep = \"p\", .step = \"a b\", .from = \"docs\" } },\n"), error.Invalid, "\"a b\"");
    try expectRefused(doc("1", good_id, one_window, ".zig = \"\",\n"), error.Invalid, "\"\"");
    try expectRefused(doc("1", good_id, one_window, ".zig = \"a\\x00b\",\n"), error.Invalid, "\"a\\x00");
    try expectRefused(doc("1", good_id, one_window, ".zig = \"a\\nb\",\n"), error.Invalid, "\"a\\n");
    try expectRefused(doc("0", good_id, one_window, ""), error.Invalid, "0");
    try expectRefused(doc("2", good_id, one_window, ""), error.TooNew, "2");
    try expectRefused(".{ .id = \"org.example.notes\" }", error.Invalid, ".{");
}

test "the name and title are text" {
    try expectRefused(
        \\.{ .format = 1, .id = "org.a.b",
        \\.name = "",
        \\.windows = .{ .main = .{ .screen = "a.zon" } } }
    , error.Invalid, "\"\"");
    try expectRefused(
        \\.{ .format = 1, .id = "org.a.b", .name = "N",
        \\.windows = .{ .main = .{ .screen = "a.zon", .title = "a\nb" } } }
    , error.Invalid, "\"a\\nb\"");
}

test "what isn't ZON, is too big or too deep is refused before parsing" {
    try testing.expectError(error.Malformed, load(testing.allocator, "[1]", null));
    try testing.expectError(error.Malformed, load(testing.allocator, ".{ .format = -1 }", null));
    try testing.expectError(error.Malformed, load(testing.allocator, ".{ .format = if }", null));
    const big = try testing.allocator.alloc(u8, max_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, ' ');
    try testing.expectError(error.TooLarge, load(testing.allocator, big, null));
    const opens: [max_depth + 1]u8 = @splat('{');
    const closes: [max_depth + 1]u8 = @splat('}');
    try testing.expectError(error.TooDeep, load(testing.allocator, &opens ++ &closes, null));
}

test "every prefix and byte flip of a manifest loads or is refused" {
    var buf: [sample.len]u8 = undefined;
    for (0..sample.len + 1) |n| {
        var p: Problem = .{};
        defer p.deinit();
        if (load(testing.allocator, sample[0..n], &p)) |m| {
            var mm = m;
            mm.deinit();
        } else |_| {}
    }
    for (0..sample.len) |i| for ([_]u8{ 0x01, 0x20, 0x80, 0xff }) |flip| {
        @memcpy(&buf, sample);
        buf[i] ^= flip;
        var p: Problem = .{};
        defer p.deinit();
        if (load(testing.allocator, &buf, &p)) |m| {
            var mm = m;
            mm.deinit();
        } else |_| {}
    };
}

/// Loads `bytes`; a refusal but out of memory is a result too.
fn loadAndFree(gpa: Allocator, bytes: []const u8) !void {
    var p: Problem = .{};
    defer p.deinit();
    var m = load(gpa, bytes, &p) catch |e| return if (e == error.OutOfMemory) e;
    m.deinit();
}

test "out of memory anywhere leaks nothing" {
    try testing.checkAllAllocationFailures(testing.allocator, loadAndFree, .{sample});
    try testing.checkAllAllocationFailures(testing.allocator, loadAndFree, .{doc("1", "\"notes\"", one_window, "")});
}

/// A format 2 made up for the test: format 1 with its `.name` called
/// `.title`, as a later studio might change it.
const V2 = struct {
    format: u32,
    id: []const u8,
    title: []const u8,
    windows: Zoir.Node.Index,

    pub fn upgrade(a: Allocator, old: V1) error{OutOfMemory}!V2 {
        return .{ .format = 2, .id = old.id, .title = try a.dupe(u8, old.name), .windows = old.windows };
    }
};

/// Where a test's `Session.open` refused, unread.
var unused_at: usize = 0;

/// Whether `bytes` read as the last of `Shapes` (what's read freed).
fn readAs(comptime Shapes: []const type, bytes: []const u8) LoadError!void {
    var s: Session = undefined;
    var at: usize = 0;
    try s.open(testing.allocator, bytes, &at);
    defer s.close();
    _ = try readFile(Shapes, &s.cx);
}

test "an older format is upgraded a step at a time; a newer one is refused" {
    var s: Session = undefined;
    try s.open(testing.allocator, doc("1", good_id, one_window, ""), &unused_at);
    defer s.close();
    const v2 = try readFile(&.{ V1, V2 }, &s.cx);
    try testing.expectEqual(2, v2.format);
    try testing.expectEqualStrings("Notes", v2.title);
    try testing.expectEqualStrings("org.example.notes", v2.id);

    var t: Session = undefined;
    try t.open(testing.allocator, ".{ .format = 2, .id = \"org.a.b\", .title = \"T\", .windows = .{} }", &unused_at);
    defer t.close();
    try testing.expectEqualStrings("T", (try readFile(&.{ V1, V2 }, &t.cx)).title);

    try testing.expectError(error.TooNew, readAs(&.{ V1, V2 }, ".{ .format = 3 }"));
    try testing.expectError(error.ParseZon, readAs(&.{ V1, V2 }, ".{ .format = 2 }"));
}

test "what's refused before parsing says where, and replaces an earlier problem" {
    var p: Problem = .{};
    defer p.deinit();
    // An earlier load's problem, then refusals with their own places.
    try testing.expectError(error.Invalid, load(testing.allocator, doc("1", "\"notes\"", one_window, ""), &p));
    try expectRefused("[1]", error.Malformed, "[");
    try expectRefused(".{ .format = 1,\n.name = if }", error.Malformed, "if");
    try expectRefused("{{{{{{{{{}}}}}}}}}", error.TooDeep, "{{{{{{{{{}");
    const big = try testing.allocator.alloc(u8, max_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, ' ');
    try testing.expectError(error.TooLarge, load(testing.allocator, big, &p));
    try testing.expectEqual(1, p.diag.errors.len);
    try testing.expectEqual(0, p.diag.errors[0].loc.line);
    try testing.expectEqual(0, p.diag.errors[0].loc.column);
}

test "a manifest that would be too big once written is refused" {
    var src: std.Io.Writer.Allocating = .init(testing.allocator);
    defer src.deinit();
    const w = &src.writer;
    try w.writeAll(".{.format=1,.id=\"org.a.b\",.name=\"N\",.windows=.{");
    for (0..max_windows) |i| {
        try w.print(".w{d}=.{{.screen=\"", .{i});
        for (0..499) |_| try w.writeAll("a/");
        try w.writeAll("aa\"},");
    }
    try w.writeAll("}}");
    try testing.expect(src.written().len <= max_bytes);
    try expectRefused(src.written(), error.Invalid, ".{.format");
}

test "a format past what an integer holds is newer" {
    try expectRefused(doc("99999999999999999999", good_id, one_window, ""), error.TooNew, "99999999999999999999");
}

test "C1 control characters aren't text; other non-ASCII is" {
    try expectRefused(doc("1", good_id, ".{ .main = .{ .screen = \"a.zon\", .title = \"a\\u{85}b\" } }", ""), error.Invalid, "\"a\\u{85}b\"");
    var m = try load(testing.allocator, doc("1", good_id, ".{ .main = .{ .screen = \"a.zon\", .title = \"Notizbüch ✓\" } }", ""), null);
    m.deinit();
}

test "out of memory refusing a window's name is out of memory" {
    try testing.checkAllAllocationFailures(testing.allocator, loadAndFree, .{doc("1", good_id, ".{ .@\"my window\" = .{ .screen = \"a.zon\" } }", "")});
    // The arena above may have room for the message: here it has none.
    var s: Session = undefined;
    try s.open(testing.allocator, doc("1", good_id, ".{ .@\"my window\" = .{ .screen = \"a.zon\" } }", ""), &unused_at);
    defer s.close();
    var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    s.cx.a = failing.allocator();
    const lit = s.cx.at(&.{.{ .field = "windows" }}).get(&s.cx.zoir).struct_literal;
    try testing.expectEqual(error.OutOfMemory, s.cx.failName(lit.vals.at(0), "x", .{}));
}

test "the generated root imports' names are no package module's" {
    try expectRefused(doc("1", good_id, one_window, ".packages = .{ .{ .dep = \"a\", .module = \"zui\" } },\n"), error.Invalid, "\"zui\"");
    try expectRefused(doc("1", good_id, one_window, ".packages = .{ .{ .dep = \"a\", .module = \"project\" } },\n"), error.Invalid, "\"project\"");
}
