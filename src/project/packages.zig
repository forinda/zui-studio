//! A project's packages: added by `zig fetch --save=<name> <url>` (the
//! download, hashes and cache are Zig's), then named in `zui.zon`'s
//! `.packages`; removed from both. This file holds the parts without a
//! process: names checked before anything runs, a dependency found and
//! taken out of `build.zig.zon` (read with `std.zig.Ast`, untrusted).
//! See docs/architecture.md, "Packages".

const std = @import("std");
const Manifest = @import("Manifest.zig");
const Ast = std.zig.Ast;

/// The longest URL taken.
pub const max_url = 2048;

/// Why `name` can't be a new package of `m` whose `build.zig.zon` is
/// `zon`, in words; null when it can.
pub fn refusal(m: *const Manifest, zon: []const u8, name: []const u8) ?[]const u8 {
    if (name.len == 0) return "Name the package.";
    if (!Manifest.identifier(name)) return "A package's name is a Zig identifier: letters, digits and _, not first a digit.";
    for (Manifest.reserved_modules) |r| if (std.mem.eql(u8, name, r)) return "That name is the studio's own: name the package otherwise.";
    if (std.mem.eql(u8, name, "z_ui")) return "That name is zui's own: name the package otherwise.";
    for (m.packages) |p| if (std.mem.eql(u8, p.dep, name) or std.mem.eql(u8, p.module, name)) return "The project has a package of that name already.";
    if (!readable(zon)) return unreadable_words;
    if (dependencySpan(zon, name) != null) return "build.zig.zon has a dependency of that name already.";
    return null;
}

/// What's said of a file the studio won't parse.
pub const unreadable_words = "build.zig.zon nests deeper than the studio reads, or holds what ZON doesn't, so it wasn't changed.";

/// Whether `text` is ZON the studio parses (its tokens and nesting
/// checked first).
pub fn readable(text: []const u8) bool {
    var p: Parsed = .{};
    return p.init(text);
}

/// Why `url` can't be fetched, in words; null when it can be tried.
pub fn urlRefusal(url: []const u8) ?[]const u8 {
    if (url.len == 0) return "Give the package's URL.";
    if (url.len > max_url or !std.unicode.utf8ValidateSlice(url) or !Manifest.noControls(url) or std.mem.indexOfScalar(u8, url, ' ') != null)
        return "That isn't a URL.";
    // A leading '-' would read as one of zig fetch's options.
    if (url[0] == '-') return "That isn't a URL.";
    return null;
}

/// The bytes of dependency `name`'s field in `zon`, from the start of
/// its line to the end of its line (the comma and newline after it), so
/// taking them out leaves the file as it was before `zig fetch --save`
/// put it in; null when there's none or `zon` doesn't read.
fn dependencySpan(zon: []const u8, name: []const u8) ?[2]usize {
    var p: Parsed = .{};
    if (!p.init(zon)) return null;
    const f = p.field("dependencies") orelse return null;
    var dbuf: [2]Ast.Node.Index = undefined;
    const deps = p.tree.fullStructInit(&dbuf, f) orelse return null;
    for (deps.ast.fields) |d| {
        if (p.tree.firstToken(d) < 3 or !std.mem.eql(u8, fieldName(&p.tree, d), name)) continue;
        return p.lineOf(zon, d);
    }
    return null;
}

fn fieldName(tree: *const Ast, value: Ast.Node.Index) []const u8 {
    return tree.tokenSlice(tree.firstToken(value) - 2);
}

/// `zon` without dependency `name` (the caller frees); null when it
/// has none.
pub fn withoutDependency(gpa: std.mem.Allocator, zon: []const u8, name: []const u8) !?[]u8 {
    const span = dependencySpan(zon, name) orelse return null;
    return try std.mem.concat(gpa, u8, &.{ zon[0..span[0]], zon[span[1]..] });
}

/// Dependency `name`'s `.hash` in `zon` (a slice of it); null when
/// there's none.
pub fn hashOf(zon: []const u8, name: []const u8) ?[]const u8 {
    const span = dependencySpan(zon, name) orelse return null;
    const field = zon[span[0]..span[1]];
    const at = std.mem.indexOf(u8, field, ".hash = \"") orelse return null;
    const rest = field[at + ".hash = \"".len ..];
    return rest[0 .. std.mem.indexOfScalar(u8, rest, '"') orelse return null];
}

/// Whether a hash `zig fetch` gave names something that isn't a Zig
/// package (no `build.zig.zon`: Zig's `N-V-__` hashes).
pub fn notAPackage(hash: []const u8) bool {
    return std.mem.startsWith(u8, hash, "N-V-__");
}

/// Zig's own error in `output`: the text after the last "error: ".
pub fn zigError(output: []const u8) ?[]const u8 {
    const at = std.mem.lastIndexOf(u8, output, "error: ") orelse return null;
    const rest = output[at + "error: ".len ..];
    return std.mem.trimEnd(u8, rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len], " \r");
}

/// A parsed ZON text in a fixed buffer (no allocation past it).
const Parsed = struct {
    buf: [64 * 1024]u8 = undefined,
    tree: Ast = undefined,

    // ponytail: a file past what 64 KiB of syntax tree holds isn't read
    // (a project's zui.zon and build.zig.zon are a few hundred bytes).
    fn init(p: *Parsed, text: []const u8) bool {
        var fba: std.heap.FixedBufferAllocator = .init(&p.buf);
        const z = fba.allocator().allocSentinel(u8, text.len, 0) catch return false;
        @memcpy(z, text);
        // Untrusted: only ZON's tokens, nesting bounded, before Zig's
        // parser (which recurses on nesting) sees it.
        var at: usize = 0;
        Manifest.shallow(z, &at) catch return false;
        p.tree = Ast.parse(fba.allocator(), z, .{ .recover = false, .mode = .zon }) catch return false;
        return p.tree.errors.len == 0;
    }

    /// Top-level field `name`'s value.
    fn field(p: *const Parsed, name: []const u8) ?Ast.Node.Index {
        var sbuf: [2]Ast.Node.Index = undefined;
        const top = p.tree.fullStructInit(&sbuf, p.tree.rootDecls()[0]) orelse return null;
        for (top.ast.fields) |f| if (p.tree.firstToken(f) >= 2 and std.mem.eql(u8, fieldName(&p.tree, f), name)) return f;
        return null;
    }

    fn end(p: *const Parsed, node: Ast.Node.Index) usize {
        const last = p.tree.lastToken(node);
        return p.tree.tokenStart(last) + p.tree.tokenSlice(last).len;
    }

    /// A field's line: from its line's start to past its comma and newline.
    fn lineOf(p: *const Parsed, text: []const u8, value: Ast.Node.Index) [2]usize {
        var start: usize = p.tree.tokenStart(p.tree.firstToken(value) - 3);
        while (start > 0 and (text[start - 1] == ' ' or text[start - 1] == '\t')) start -= 1;
        var e = p.end(value);
        if (e < text.len and text[e] == ',') e += 1;
        while (e < text.len and (text[e] == ' ' or text[e] == '\t')) e += 1;
        if (e < text.len and text[e] == '\n') e += 1;
        return .{ start, e };
    }
};

/// The package entry zui.zon gets: dependency and module both `name`.
fn entry(buf: []u8, name: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, ".{{ .dep = \"{s}\", .module = \"{s}\" }}", .{ name, name }) catch unreachable;
}

/// zui.zon's `text` with package `name` (an identifier: checked by
/// `refusal`) added as text: after the last entry of `.packages`, else a
/// `.packages` line before the closing brace. The rest kept as written.
pub fn withPackage(gpa: std.mem.Allocator, text: []const u8, name: []const u8) ![]u8 {
    if (!Manifest.identifier(name)) return error.Invalid;
    const p = try gpa.create(Parsed);
    defer gpa.destroy(p);
    if (!p.init(text)) return error.Invalid;
    var eb: [2 * Manifest.max_name + 40]u8 = undefined;
    const e = entry(&eb, name);
    if (p.field("packages")) |v| {
        var abuf: [2]Ast.Node.Index = undefined;
        const items = p.tree.fullArrayInit(&abuf, v) orelse return error.Invalid;
        if (items.ast.elements.len == 0) return error.Invalid;
        const at = p.end(items.ast.elements[items.ast.elements.len - 1]);
        return std.mem.concat(gpa, u8, &.{ text[0..at], ", ", e, text[at..] });
    }
    const root = p.tree.rootDecls()[0];
    const close = p.tree.tokenStart(p.tree.lastToken(root));
    var line = close;
    while (line > 0 and text[line - 1] != '\n') line -= 1;
    // The closing brace on a line of its own: the new field before it.
    if (std.mem.trim(u8, text[line..close], " \t").len != 0) return error.Invalid;
    return std.mem.concat(gpa, u8, &.{ text[0..line], "    .packages = .{", e, "},\n", text[line..] });
}

/// zui.zon's `text` without package `name` (by its dependency); the
/// `.packages` line gone with its last entry. Null when it has none.
pub fn withoutPackage(gpa: std.mem.Allocator, text: []const u8, name: []const u8) !?[]u8 {
    const p = try gpa.create(Parsed);
    defer gpa.destroy(p);
    if (!p.init(text)) return null;
    const v = p.field("packages") orelse return null;
    var abuf: [2]Ast.Node.Index = undefined;
    const items = p.tree.fullArrayInit(&abuf, v) orelse return null;
    const els = items.ast.elements;
    for (els, 0..) |el, k| {
        var sbuf: [2]Ast.Node.Index = undefined;
        const st = p.tree.fullStructInit(&sbuf, el) orelse continue;
        const dep = for (st.ast.fields) |f| {
            if (p.tree.firstToken(f) >= 2 and std.mem.eql(u8, fieldName(&p.tree, f), "dep")) break p.tree.tokenSlice(p.tree.firstToken(f));
        } else continue;
        if (dep.len < 2 or !std.mem.eql(u8, dep[1 .. dep.len - 1], name)) continue;
        if (els.len == 1) {
            const span = p.lineOf(text, v);
            return try std.mem.concat(gpa, u8, &.{ text[0..span[0]], text[span[1]..] });
        }
        // From the end of the one before to its end; the first, from its
        // start to the start of the next.
        const span: [2]usize = if (k > 0)
            .{ p.end(els[k - 1]), p.end(el) }
        else
            .{ p.tree.tokenStart(p.tree.firstToken(el)), p.tree.tokenStart(p.tree.firstToken(els[1])) };
        return try std.mem.concat(gpa, u8, &.{ text[0..span[0]], text[span[1]..] });
    }
    return null;
}

const testing = std.testing;

const before =
    \\.{
    \\    .name = .testapp,
    \\    .version = "0.0.0",
    \\    .fingerprint = 0xb172b1a65a17e0d1,
    \\    .dependencies = .{
    \\        .z_ui = .{ .path = "x" },
    \\    },
    \\    .paths = .{""},
    \\}
    \\
;

// What zig fetch --save=hello writes into `before` (Zig 0.17).
const after =
    \\.{
    \\    .name = .testapp,
    \\    .version = "0.0.0",
    \\    .fingerprint = 0xb172b1a65a17e0d1,
    \\    .dependencies = .{
    \\        .z_ui = .{ .path = "x" },
    \\        .hello = .{
    \\            .url = "file:///tmp/pkg.tar.gz",
    \\            .hash = "greet-0.0.0--y-eLd4BAADjYqJkbsNTuGMBXr6CW9FoLX_rOF4TrLYP",
    \\        },
    \\    },
    \\    .paths = .{""},
    \\}
    \\
;

test "a dependency zig fetch saved is taken out, leaving the file byte for byte as it was" {
    const out = (try withoutDependency(testing.allocator, after, "hello")).?;
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(before, out);
    try testing.expectEqualStrings("greet-0.0.0--y-eLd4BAADjYqJkbsNTuGMBXr6CW9FoLX_rOF4TrLYP", hashOf(after, "hello").?);
    try testing.expect(try withoutDependency(testing.allocator, after, "nope") == null);
    try testing.expect(hashOf("not zon {", "hello") == null);
    try testing.expect(notAPackage("N-V-__8AAAIAAAAx0mjvzdx7iqYK"));
    try testing.expectEqualStrings("unable to open ./nope.tar.gz: FileNotFound", zigError("info: x\nerror: unable to open ./nope.tar.gz: FileNotFound\n").?);
}

test "names refused before anything runs: not an identifier, the studio's own, a clash; URLs that aren't" {
    var m = try Manifest.load(testing.allocator, ".{ .format = 1, .id = \"org.a.b\", .name = \"N\", .windows = .{ .main = .{ .screen = \"s.zon\" } }, .packages = .{.{ .dep = \"greet\", .module = \"greet\" }} }", null);
    defer m.deinit();
    try testing.expect(refusal(&m, after, "my-pkg") != null);
    try testing.expect(refusal(&m, after, "2fa") != null);
    try testing.expect(refusal(&m, after, "") != null);
    try testing.expect(refusal(&m, after, "zui") != null);
    try testing.expect(refusal(&m, after, "z_ui") != null);
    try testing.expect(refusal(&m, after, "greet") != null);
    try testing.expect(refusal(&m, after, "hello") != null);
    try testing.expect(refusal(&m, after, "sqlite") == null);
    try testing.expect(urlRefusal("") != null);
    try testing.expect(urlRefusal("--help") != null);
    try testing.expect(urlRefusal("a b") != null);
    try testing.expect(urlRefusal("https://x/\x00") != null);
    try testing.expect(urlRefusal("git+https://example.com/a.git#v1") == null);
}

test "build.zig.zon read defensively: every prefix and byte flips never panic" {
    var i: usize = 0;
    while (i <= after.len) : (i += 1) {
        _ = hashOf(after[0..i], "hello");
        if (try withoutDependency(testing.allocator, after[0..i], "hello")) |o| testing.allocator.free(o);
    }
    var b: [after.len]u8 = after.*;
    for (0..b.len) |k| {
        b[k] ^= 0x5a;
        _ = hashOf(&b, "hello");
        if (try withoutDependency(testing.allocator, &b, "hello")) |o| testing.allocator.free(o);
        b[k] ^= 0x5a;
    }
}

test "a package named in zui.zon as text, the person's formatting kept; taken out, the file as it was" {
    const plain =
        \\.{
        \\    .format = 1,
        \\    .name = "Notes",
        \\    .windows = .{ .main = .{ .screen = "screens/main.zon" } },
        \\}
        \\
    ;
    const one = try withPackage(testing.allocator, plain, "greet");
    defer testing.allocator.free(one);
    try testing.expectEqualStrings(
        \\.{
        \\    .format = 1,
        \\    .name = "Notes",
        \\    .windows = .{ .main = .{ .screen = "screens/main.zon" } },
        \\    .packages = .{.{ .dep = "greet", .module = "greet" }},
        \\}
        \\
    , one);
    const two = try withPackage(testing.allocator, one, "sqlite");
    defer testing.allocator.free(two);
    try testing.expect(std.mem.indexOf(u8, two, ".packages = .{.{ .dep = \"greet\", .module = \"greet\" }, .{ .dep = \"sqlite\", .module = \"sqlite\" }},") != null);
    const back1 = (try withoutPackage(testing.allocator, two, "sqlite")).?;
    defer testing.allocator.free(back1);
    try testing.expectEqualStrings(one, back1);
    const back0 = (try withoutPackage(testing.allocator, one, "greet")).?;
    defer testing.allocator.free(back0);
    try testing.expectEqualStrings(plain, back0);
    // The first of two taken out.
    const first = (try withoutPackage(testing.allocator, two, "greet")).?;
    defer testing.allocator.free(first);
    try testing.expect(std.mem.indexOf(u8, first, ".packages = .{.{ .dep = \"sqlite\", .module = \"sqlite\" }},") != null);
    try testing.expect(try withoutPackage(testing.allocator, plain, "greet") == null);
    // Every prefix: never a panic.
    var i: usize = 0;
    while (i <= two.len) : (i += 1) {
        if (withPackage(testing.allocator, two[0..i], "x")) |o| testing.allocator.free(o) else |_| {}
        if (try withoutPackage(testing.allocator, two[0..i], "greet")) |o| testing.allocator.free(o);
    }
}

test "a build.zig.zon nested past the bound, or with tokens ZON doesn't use, isn't parsed: refused" {
    const deep =
        \\.{
        \\    .name = .testapp,
        \\    .x = .{ .a = .{ .b = .{ .c = .{ .d = .{ .e = .{ .f = .{ .g = .{} } } } } } } },
        \\    .dependencies = .{
        \\        .hello = .{ .url = "u", .hash = "h" },
        \\    },
        \\}
        \\
    ;
    try testing.expect(hashOf(deep, "hello") == null);
    try testing.expect(try withoutDependency(testing.allocator, deep, "hello") == null);
    try testing.expectError(error.Invalid, withPackage(testing.allocator, deep, "greet"));
    try testing.expect(try withoutPackage(testing.allocator, deep, "hello") == null);
    const hostile =
        \\.{
        \\    .name = .testapp,
        \\    .x = 1 + 2,
        \\    .dependencies = .{
        \\        .hello = .{ .url = "u", .hash = "h" },
        \\    },
        \\}
        \\
    ;
    try testing.expect(hashOf(hostile, "hello") == null);
    try testing.expect(try withoutDependency(testing.allocator, hostile, "hello") == null);
    // A runaway nesting: refused before Zig's parser recurses on it.
    const runaway = try testing.allocator.alloc(u8, 200_000);
    defer testing.allocator.free(runaway);
    for (runaway[0..100_000]) |*c| c.* = '(';
    for (runaway[100_000..]) |*c| c.* = ')';
    try testing.expect(hashOf(runaway, "hello") == null);
}

test "a build.zig.zon the studio won't parse refuses a new package, said" {
    var m = try Manifest.load(testing.allocator, ".{ .format = 1, .id = \"org.a.b\", .name = \"N\", .windows = .{ .main = .{ .screen = \"s.zon\" } } }", null);
    defer m.deinit();
    try testing.expectEqualStrings(unreadable_words, refusal(&m, ".{ .x = 1 + 2 }", "sqlite").?);
}
