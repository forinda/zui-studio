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
        if (p.tree.firstToken(d) < 3 or !tokenIs(fieldName(&p.tree, d), name)) continue;
        return p.lineOf(zon, d);
    }
    return null;
}

fn fieldName(tree: *const Ast, value: Ast.Node.Index) []const u8 {
    return tree.tokenSlice(tree.firstToken(value) - 2);
}

/// Whether `tok` (an identifier, an `@"..."` one or a string literal)
/// is `name` once decoded, as Zig reads it.
fn tokenIs(tok: []const u8, name: []const u8) bool {
    const t = if (tok.len > 0 and tok[0] == '@') tok[1..] else tok;
    if (t.len == 0 or t[0] != '"') return std.mem.eql(u8, t, name);
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const r = std.zig.string_literal.parseWrite(&w, t) catch return false;
    return r == .success and std.mem.eql(u8, w.buffered(), name);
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
        for (top.ast.fields) |f| if (p.tree.firstToken(f) >= 2 and tokenIs(fieldName(&p.tree, f), name)) return f;
        return null;
    }

    fn end(p: *const Parsed, node: Ast.Node.Index) usize {
        const last = p.tree.lastToken(node);
        return p.tree.tokenStart(last) + p.tree.tokenSlice(last).len;
    }

    /// The comma token right after `node`, if any: its start and end.
    fn commaAfter(p: *const Parsed, node: Ast.Node.Index) ?[2]usize {
        const next = p.tree.lastToken(node) + 1;
        if (next >= p.tree.tokens.len or p.tree.tokenTag(next) != .comma) return null;
        const at = p.tree.tokenStart(next);
        return .{ at, at + 1 };
    }

    /// A field's line: from its line's start to past its comma and newline.
    fn lineOf(p: *const Parsed, text: []const u8, value: Ast.Node.Index) [2]usize {
        var start: usize = p.tree.tokenStart(p.tree.firstToken(value) - 3);
        while (start > 0 and (text[start - 1] == ' ' or text[start - 1] == '\t')) start -= 1;
        var e = if (p.commaAfter(value)) |c| c[1] else p.end(value);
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
    var eb: [2 * (2 * Manifest.max_name + 40)]u8 = undefined;
    const e = entry(&eb, name);
    if (p.field("packages")) |v| {
        var abuf: [2]Ast.Node.Index = undefined;
        if (p.tree.fullArrayInit(&abuf, v)) |items| if (items.ast.elements.len > 0) {
            const at = p.end(items.ast.elements[items.ast.elements.len - 1]);
            return std.mem.concat(gpa, u8, &.{ text[0..at], ", ", e, text[at..] });
        };
        // `.{}`: the first entry between its braces.
        var sbuf: [2]Ast.Node.Index = undefined;
        const empty = p.tree.fullStructInit(&sbuf, v) orelse return error.Invalid;
        if (empty.ast.fields.len != 0) return error.Invalid;
        const brace = p.tree.firstToken(v) + 1;
        if (p.tree.tokenTag(brace) != .l_brace) return error.Invalid;
        const at = p.tree.tokenStart(brace) + 1;
        const close = p.tree.tokenStart(p.tree.lastToken(v));
        // What's between the braces (a comment) kept, after the entry.
        if (std.mem.trim(u8, text[at..close], " \t\r\n").len > 0)
            return std.mem.concat(gpa, u8, &.{ text[0..at], e, ",", text[at..] });
        return std.mem.concat(gpa, u8, &.{ text[0..at], e, text[close..] });
    }
    const root = p.tree.rootDecls()[0];
    var rbuf: [2]Ast.Node.Index = undefined;
    const top = p.tree.fullStructInit(&rbuf, root) orelse return error.Invalid;
    const close = p.tree.tokenStart(p.tree.lastToken(root));
    var line = close;
    while (line > 0 and text[line - 1] != '\n') line -= 1;
    const field = std.fmt.bufPrint(eb[e.len..], ".packages = .{{{s}}}", .{e}) catch return error.Invalid;
    const fields = top.ast.fields;
    const last: ?Ast.Node.Index = if (fields.len > 0) fields[fields.len - 1] else null;
    const comma = if (last) |l| p.commaAfter(l) else null;
    // The closing brace on a line of its own: a line before it.
    if (std.mem.trim(u8, text[line..close], " \t").len == 0) {
        if (last != null and comma == null) {
            const at = p.end(last.?);
            return std.mem.concat(gpa, u8, &.{ text[0..at], ",", text[at..line], "    ", field, ",\n", text[line..] });
        }
        return std.mem.concat(gpa, u8, &.{ text[0..line], "    ", field, ",\n", text[line..] });
    }
    // On one line: after the last field (and its comma), else after `{`.
    if (comma) |c| return std.mem.concat(gpa, u8, &.{ text[0..c[1]], " ", field, ",", text[c[1]..] });
    if (last) |l| {
        const at = p.end(l);
        return std.mem.concat(gpa, u8, &.{ text[0..at], ", ", field, text[at..] });
    }
    const at = p.tree.tokenStart(p.tree.firstToken(root) + 1) + 1;
    return std.mem.concat(gpa, u8, &.{ text[0..at], " ", field, " ", text[close..] });
}

/// zui.zon's `text` without package `name` (by its dependency); the
/// `.packages` line gone with its last entry. Null when it has none;
/// `Unreadable` when the studio can't parse it.
pub fn withoutPackage(gpa: std.mem.Allocator, text: []const u8, name: []const u8) !?[]u8 {
    const p = try gpa.create(Parsed);
    defer gpa.destroy(p);
    if (!p.init(text)) return error.Unreadable;
    const v = p.field("packages") orelse return null;
    var abuf: [2]Ast.Node.Index = undefined;
    const items = p.tree.fullArrayInit(&abuf, v) orelse return null;
    const els = items.ast.elements;
    for (els, 0..) |el, k| {
        var sbuf: [2]Ast.Node.Index = undefined;
        const st = p.tree.fullStructInit(&sbuf, el) orelse continue;
        const dep = for (st.ast.fields) |f| {
            if (p.tree.firstToken(f) >= 2 and tokenIs(fieldName(&p.tree, f), "dep")) break p.tree.tokenSlice(p.tree.firstToken(f));
        } else continue;
        if (dep.len < 2 or dep[0] != '"' or !tokenIs(dep, name)) continue;
        if (els.len == 1) {
            const span = p.lineOf(text, v);
            return try std.mem.concat(gpa, u8, &.{ text[0..span[0]], text[span[1]..] });
        }
        // The entry and one separator, the comments of those beside it kept.
        const first = p.tree.tokenStart(p.tree.firstToken(el));
        var ls = first;
        while (ls > 0 and (text[ls - 1] == ' ' or text[ls - 1] == '\t')) ls -= 1;
        const own_line = ls == 0 or text[ls - 1] == '\n';
        if (p.commaAfter(el)) |c| {
            // It and its comma (on its own line: the line, its comment too).
            var e = c[1];
            while (e < text.len and (text[e] == ' ' or text[e] == '\t')) e += 1;
            if (own_line and (e >= text.len or text[e] == '\n' or std.mem.startsWith(u8, text[e..], "//"))) {
                while (e < text.len and text[e] != '\n') e += 1;
                if (e < text.len) e += 1;
                return try std.mem.concat(gpa, u8, &.{ text[0..ls], text[e..] });
            }
            return try std.mem.concat(gpa, u8, &.{ text[0..first], text[e..] });
        }
        // The last, with no comma: the one before's comma goes instead.
        const prev = p.commaAfter(els[k - 1]) orelse return error.Unreadable;
        var e = p.end(el);
        if (!own_line) return try std.mem.concat(gpa, u8, &.{ text[0..prev[0]], text[e..] });
        while (e < text.len and (text[e] == ' ' or text[e] == '\t')) e += 1;
        if (e < text.len and text[e] == '\n') e += 1;
        return try std.mem.concat(gpa, u8, &.{ text[0..prev[0]], text[prev[1]..ls], text[e..] });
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
        if (withoutPackage(testing.allocator, two[0..i], "greet") catch null) |o| testing.allocator.free(o);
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
    try testing.expectError(error.Unreadable, withoutPackage(testing.allocator, deep, "hello"));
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

test "names written escaped or quoted are the names they decode to" {
    const quoted =
        \\.{
        \\    .name = .testapp,
        \\    .dependencies = .{
        \\        .@"greet" = .{ .url = "u", .hash = "h" },
        \\    },
        \\}
        \\
    ;
    try testing.expectEqualStrings("h", hashOf(quoted, "greet").?);
    const out = (try withoutDependency(testing.allocator, quoted, "greet")).?;
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "greet") == null);
    var m = try Manifest.load(testing.allocator, ".{ .format = 1, .id = \"org.a.b\", .name = \"N\", .windows = .{ .main = .{ .screen = \"s.zon\" } } }", null);
    defer m.deinit();
    try testing.expect(refusal(&m, quoted, "greet") != null);
    const escaped = ".{ .format = 1, .name = \"N\", .packages = .{.{ .dep = \"\\x67reet\", .module = \"greet\" }} }";
    const back = (try withoutPackage(testing.allocator, escaped, "greet")).?;
    defer testing.allocator.free(back);
    try testing.expect(std.mem.indexOf(u8, back, "packages") == null);
}

test "a dependency's comma after a space is taken out with it" {
    const spaced =
        \\.{
        \\    .name = .testapp,
        \\    .dependencies = .{
        \\        .z_ui = .{ .path = "x" },
        \\        .hello = .{ .path = "y" } ,
        \\    },
        \\}
        \\
    ;
    const out = (try withoutDependency(testing.allocator, spaced, "hello")).?;
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(
        \\.{
        \\    .name = .testapp,
        \\    .dependencies = .{
        \\        .z_ui = .{ .path = "x" },
        \\    },
        \\}
        \\
    , out);
}

test "a package added to an empty list, a one-line manifest, and after a last field without a comma" {
    const cases = [_][2][]const u8{
        .{ ".{ .format = 1, .name = \"N\", .packages = .{} }", ".{ .format = 1, .name = \"N\", .packages = .{.{ .dep = \"greet\", .module = \"greet\" }} }" },
        .{ ".{ .format = 1, .name = \"N\" }", ".{ .format = 1, .name = \"N\", .packages = .{.{ .dep = \"greet\", .module = \"greet\" }} }" },
        .{ ".{ .format = 1, .name = \"N\", }", ".{ .format = 1, .name = \"N\", .packages = .{.{ .dep = \"greet\", .module = \"greet\" }}, }" },
        .{ ".{\n    .format = 1,\n    .name = \"N\"\n}\n", ".{\n    .format = 1,\n    .name = \"N\",\n    .packages = .{.{ .dep = \"greet\", .module = \"greet\" }},\n}\n" },
    };
    for (cases) |c| {
        const out = try withPackage(testing.allocator, c[0], "greet");
        defer testing.allocator.free(out);
        try testing.expectEqualStrings(c[1], out);
    }
}

test "a zui.zon the studio can't parse is an error to remove from, not a package missing" {
    const big = try testing.allocator.alloc(u8, Manifest.max_bytes);
    defer testing.allocator.free(big);
    const head = ".{ .format = 1, .name = \"N\", .packages = .{.{ .dep = \"greet\", .module = \"greet\" }} }";
    @memcpy(big[0..head.len], head);
    @memset(big[head.len..], ' ');
    try testing.expectError(error.Unreadable, withoutPackage(testing.allocator, big, "greet"));
}

test "a package taken out keeps the comments of those beside it" {
    const text =
        \\.{
        \\    .packages = .{
        \\        .{ .dep = "a", .module = "a" }, // keep a
        \\        .{ .dep = "b", .module = "b" },
        \\        .{ .dep = "c", .module = "c" }, // keep c
        \\    },
        \\}
        \\
    ;
    const mid = (try withoutPackage(testing.allocator, text, "b")).?;
    defer testing.allocator.free(mid);
    try testing.expectEqualStrings(
        \\.{
        \\    .packages = .{
        \\        .{ .dep = "a", .module = "a" }, // keep a
        \\        .{ .dep = "c", .module = "c" }, // keep c
        \\    },
        \\}
        \\
    , mid);
    const last_no_comma =
        \\.{
        \\    .packages = .{
        \\        .{ .dep = "a", .module = "a" }, // keep a
        \\        .{ .dep = "b", .module = "b" }
        \\    },
        \\}
        \\
    ;
    const last = (try withoutPackage(testing.allocator, last_no_comma, "b")).?;
    defer testing.allocator.free(last);
    try testing.expectEqualStrings(
        \\.{
        \\    .packages = .{
        \\        .{ .dep = "a", .module = "a" } // keep a
        \\    },
        \\}
        \\
    , last);
}

test "a package added to an empty list keeps what's between its braces" {
    const text = ".{ .format = 1, .packages = .{ // keep this note\n    } }";
    const out = try withPackage(testing.allocator, text, "greet");
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "// keep this note") != null);
    try testing.expect(std.mem.indexOf(u8, out, ".{ .dep = \"greet\", .module = \"greet\" }") != null);
    try testing.expect(readable(out));
}
