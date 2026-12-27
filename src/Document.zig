//! A design document: frames and the shapes in them, as plain data. No
//! UI here: the canvas draws it, the layers panel lists it, the
//! properties panel edits it. Coordinates are document units (logical
//! pixels at 100 % zoom), every node's rect absolute, not relative to its
//! parent: moving a frame moves its children with it (`move`).

const std = @import("std");
const Color = @import("zui").Color;

const Document = @This();

/// Nodes a document holds, at most.
// ponytail: a fixed array, no allocation; a growing list once designs
// pass a few hundred nodes.
pub const max_nodes = 256;
/// A name's bytes, at most (longer ones are cut).
pub const max_name = 32;
/// The farthest a node's x or y is from the origin, either way: edits
/// stop there, and a design file is read within it.
pub const max_coord: f32 = 1e5;

/// What a node is.
pub const Kind = enum { frame, rectangle, ellipse, text };

/// A rectangle in document units.
pub const Rect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    /// Whether the point is inside.
    pub fn contains(r: Rect, x: f32, y: f32) bool {
        return x >= r.x and y >= r.y and x < r.x + r.w and y < r.y + r.h;
    }
};

/// One frame or shape.
pub const Node = struct {
    kind: Kind,
    name_buf: [max_name]u8 = undefined,
    name_len: u8 = 0,
    rect: Rect,
    fill: Color,
    /// The frame it is in; null at the top level.
    parent: ?u16 = null,

    /// Its name, as the layers panel shows it.
    pub fn name(n: *const Node) []const u8 {
        return n.name_buf[0..n.name_len];
    }
};

/// A node as a design file keeps it (`zui.Persisted`'s plain values).
pub const StoredNode = struct {
    kind: Kind = .rectangle,
    name: std.ArrayList(u8) = .empty,
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,
    /// 0xRRGGBBAA.
    fill: u32 = 0x000000ff,
    parent: ?u16 = null,
};

/// The document as a design file keeps it.
// ponytail: a JSON file in the studio's folder of the project, until
// screens are saved as their ZON (#1).
pub const Stored = struct {
    nodes: std.ArrayList(StoredNode) = .empty,
};

/// `d` into `out` (its lists reused).
pub fn store(d: *const Document, gpa: std.mem.Allocator, out: *Stored) !void {
    for (out.nodes.items) |*n| n.name.deinit(gpa);
    out.nodes.clearRetainingCapacity();
    try out.nodes.ensureTotalCapacity(gpa, d.len);
    for (d.nodes[0..d.len]) |*n| {
        var name: std.ArrayList(u8) = .empty;
        try name.appendSlice(gpa, n.name());
        out.nodes.appendAssumeCapacity(.{
            .kind = n.kind,
            .name = name,
            .x = n.rect.x,
            .y = n.rect.y,
            .w = n.rect.w,
            .h = n.rect.h,
            .fill = @as(u32, n.fill.r) << 24 | @as(u32, n.fill.g) << 16 | @as(u32, n.fill.b) << 8 | n.fill.a,
            .parent = n.parent,
        });
    }
}

/// A design file's document (untrusted): past `max_nodes` cut, numbers
/// that aren't finite 0 (others held within ±1e5), a parent that isn't
/// an earlier frame none.
pub fn fromStored(s: *const Stored) Document {
    var d: Document = .{};
    for (s.nodes.items) |n| {
        const k = d.len;
        const parent: ?u16 = if (n.parent) |pi| (if (pi < k and d.nodes[pi].kind == .frame) pi else null) else null;
        const c = n.fill;
        _ = d.add(n.kind, n.name.items, .{ .x = finite(n.x), .y = finite(n.y), .w = @max(0, finite(n.w)), .h = @max(0, finite(n.h)) }, .{ .r = @truncate(c >> 24), .g = @truncate(c >> 16), .b = @truncate(c >> 8), .a = @truncate(c) }, parent) catch break;
    }
    return d;
}

fn finite(v: f32) f32 {
    return if (std.math.isFinite(v)) std.math.clamp(v, -max_coord, max_coord) else 0;
}

/// A hash of what's drawn (not the selection): a change to it is an edit.
pub fn hash(d: *const Document) u64 {
    var h = std.hash.Wyhash.init(0);
    for (d.nodes[0..d.len]) |*n| {
        h.update(std.mem.asBytes(&n.kind));
        h.update(n.name());
        h.update(std.mem.asBytes(&n.rect));
        h.update(&.{ n.fill.r, n.fill.g, n.fill.b, n.fill.a });
        h.update(std.mem.asBytes(&n.parent));
    }
    return h.final();
}

nodes: [max_nodes]Node = undefined,
len: u16 = 0,
/// The node selected, if any.
selected: ?u16 = null,

/// Adds a node; its index, or `error.Full`. Its name is kept valid
/// UTF-8 whoever calls: cut at `max_name` on a character, and at the
/// first byte that isn't UTF-8.
pub fn add(d: *Document, kind: Kind, name: []const u8, rect: Rect, fill: Color, parent: ?u16) error{Full}!u16 {
    if (d.len >= max_nodes) return error.Full;
    var n: Node = .{ .kind = kind, .rect = rect, .fill = fill, .parent = parent };
    n.rect.x = std.math.clamp(rect.x, -max_coord, max_coord);
    n.rect.y = std.math.clamp(rect.y, -max_coord, max_coord);
    var len: usize = 0;
    while (len < name.len) {
        const step = std.unicode.utf8ByteSequenceLength(name[len]) catch break;
        if (len + step > @min(name.len, max_name)) break;
        _ = std.unicode.utf8Decode(name[len..][0..step]) catch break;
        len += step;
    }
    @memcpy(n.name_buf[0..len], name[0..len]);
    n.name_len = @intCast(len);
    d.nodes[d.len] = n;
    d.len += 1;
    return d.len - 1;
}

/// Every node, in the order added (drawn in this order: later on top).
pub fn all(d: *Document) []Node {
    return d.nodes[0..d.len];
}

/// Selects node `i`, or nothing.
pub fn select(d: *Document, i: ?u16) void {
    d.selected = if (i) |k| (if (k < d.len) k else null) else null;
}

/// The topmost node under the point: shapes over the frames they're in.
pub fn hit(d: *const Document, x: f32, y: f32) ?u16 {
    var i = d.len;
    while (i > 0) {
        i -= 1;
        if (d.nodes[i].rect.contains(x, y)) return i;
    }
    return null;
}

/// Moves node `i` by (dx, dy), its children with it, no further than
/// keeps each within `max_coord` (so they keep their places in it).
pub fn move(d: *Document, i: u16, dx: f32, dy: f32) void {
    if (i >= d.len) return;
    var buf: [max_nodes]u16 = undefined;
    const sub = d.subtree(i, &buf);
    const by = d.within(sub, dx, dy);
    for (sub) |k| {
        d.nodes[k].rect.x += by[0];
        d.nodes[k].rect.y += by[1];
    }
}

/// (dx, dy) cut so that every node of `sub` moved by it stays within
/// `max_coord`.
fn within(d: *const Document, sub: []const u16, dx: f32, dy: f32) [2]f32 {
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (sub) |k| {
        const r = d.nodes[k].rect;
        lo = .{ @min(lo[0], r.x), @min(lo[1], r.y) };
        hi = .{ @max(hi[0], r.x), @max(hi[1], r.y) };
    }
    var out: [2]f32 = .{ dx, dy };
    for (0..2) |a| {
        if (!std.math.isFinite(out[a])) out[a] = 0;
        out[a] = std.math.clamp(out[a], @min(0, -max_coord - lo[a]), @max(0, max_coord - hi[a]));
    }
    return out;
}

/// Whether node `k` is somewhere inside node `i`.
fn inside(d: *const Document, k: u16, i: u16) bool {
    var p = d.nodes[k].parent;
    while (p) |q| : (p = d.nodes[q].parent) if (q == i) return true;
    return false;
}

/// How deep node `i` is: 0 at the top level.
pub fn depth(d: *const Document, i: u16) usize {
    var n: usize = 0;
    var p = d.nodes[i].parent;
    while (p) |q| : (p = d.nodes[q].parent) n += 1;
    return n;
}

/// The nodes as the layers panel lists them: each followed by what is
/// inside it. Returns how many it wrote into `out`.
pub fn layers(d: *const Document, out: *[max_nodes]u16) []u16 {
    var n: usize = 0;
    d.children(null, out, &n);
    return out[0..n];
}

fn children(d: *const Document, parent: ?u16, out: *[max_nodes]u16, n: *usize) void {
    for (d.nodes[0..d.len], 0..) |node, k| if (node.parent == parent) {
        out[n.*] = @intCast(k);
        n.* += 1;
        d.children(@intCast(k), out, n);
    };
}

/// The frame a point is in, topmost: where a new shape goes.
pub fn frameAt(d: *const Document, x: f32, y: f32) ?u16 {
    var i = d.len;
    while (i > 0) {
        i -= 1;
        if (d.nodes[i].kind == .frame and d.nodes[i].rect.contains(x, y)) return i;
    }
    return null;
}

/// The starting document: "Frame 1" with a few shapes in it.
/// Node `i` and everything in it, in order (`out`'s first entries).
pub fn subtree(d: *const Document, i: u16, out: *[max_nodes]u16) []u16 {
    var n: usize = 0;
    for (0..d.len) |k| {
        var at: ?u16 = @intCast(k);
        while (at) |a| : (at = d.nodes[a].parent) if (a == i) {
            out[n] = @intCast(k);
            n += 1;
            break;
        };
    }
    return out[0..n];
}

/// Takes node `i` out, a frame with everything in it; the selection
/// cleared.
pub fn remove(d: *Document, i: u16) void {
    if (i >= d.len) return;
    var buf: [max_nodes]u16 = undefined;
    const gone = d.subtree(i, &buf);
    var map: [max_nodes]?u16 = @splat(null);
    var n: u16 = 0;
    for (0..d.len) |k| {
        if (std.mem.indexOfScalar(u16, gone, @intCast(k)) != null) continue;
        map[k] = n;
        d.nodes[n] = d.nodes[k];
        n += 1;
    }
    for (d.nodes[0..n]) |*node| node.parent = if (node.parent) |p| map[p] else null;
    d.len = n;
    d.selected = null;
}

/// Copies node `i` (a frame with what's in it) moved by `dx`, `dy`,
/// after the rest; the copy's index, selected.
pub fn duplicate(d: *Document, i: u16, dx: f32, dy: f32) error{Full}!u16 {
    if (i >= d.len) return error.Full;
    var buf: [max_nodes]u16 = undefined;
    const from = d.subtree(i, &buf);
    if (d.len + from.len > max_nodes) return error.Full;
    const first = d.len;
    const by = d.within(from, dx, dy);
    for (from, 0..) |k, j| {
        var node = d.nodes[k];
        node.rect.x += by[0];
        node.rect.y += by[1];
        if (k != i) node.parent = first + @as(u16, @intCast(std.mem.indexOfScalar(u16, from, node.parent.?).?));
        d.nodes[first + j] = node;
    }
    d.len += @intCast(from.len);
    d.selected = first;
    return first;
}

/// The clipboard's form of nodes: a parent is an index into the list.
pub const ClipNode = struct {
    kind: Kind,
    name: []const u8,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    /// 0xRRGGBBAA.
    fill: u32,
    parent: ?u16,
};

/// The clipboard's own type for the studio's nodes.
pub const clip_mime = "application/x.zui-studio.nodes+zon";

/// Node `i` (and what's in it) as ZON for the clipboard.
pub fn writeNodes(d: *const Document, i: u16, w: *std.Io.Writer) std.Io.Writer.Error!void {
    var buf: [max_nodes]u16 = undefined;
    const from = d.subtree(i, &buf);
    var list: [max_nodes]ClipNode = undefined;
    for (from, 0..) |k, j| {
        const n = &d.nodes[k];
        list[j] = .{
            .kind = n.kind,
            .name = n.name(),
            .x = n.rect.x,
            .y = n.rect.y,
            .w = n.rect.w,
            .h = n.rect.h,
            .fill = @as(u32, n.fill.r) << 24 | @as(u32, n.fill.g) << 16 | @as(u32, n.fill.b) << 8 | n.fill.a,
            .parent = if (k == i) null else @intCast(std.mem.indexOfScalar(u16, from, n.parent.?).?),
        };
    }
    try std.zon.stringify.serialize(.{ .nodes = list[0..from.len] }, .{}, w);
}

/// Nodes from the clipboard's ZON (untrusted: its tokens and nesting
/// checked before Zig's parser; at most what fits, numbers held, a
/// parent only an earlier frame of the paste) added after the rest,
/// the first moved to `x`, `y` and the others with it. The first's
/// index; `NotNodes` when it isn't the studio's nodes.
pub fn paste(d: *Document, gpa: std.mem.Allocator, text: []const u8, x: f32, y: f32) error{ NotNodes, Full, OutOfMemory }!u16 {
    if (text.len > 1 << 20) return error.NotNodes;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const z = try a.allocSentinel(u8, text.len, 0);
    @memcpy(z, text);
    var at: usize = 0;
    @import("project/Manifest.zig").shallowWith(z, &at, true) catch return error.NotNodes;
    var diag: std.zon.parse.Diagnostics = .{ .errors = &.{} };
    const clip = std.zon.parse.fromSlice(struct { nodes: []const ClipNode }, .{ .gpa = gpa, .arena = a, .source = z, .diagnostics = &diag }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotNodes,
    };
    if (clip.nodes.len == 0) return error.NotNodes;
    for (clip.nodes) |n| if (!std.unicode.utf8ValidateSlice(n.name)) return error.NotNodes;
    if (d.len >= max_nodes) return error.Full;
    const first = d.len;
    const dx = x - finite(clip.nodes[0].x);
    const dy = y - finite(clip.nodes[0].y);
    for (clip.nodes, 0..) |n, j| {
        const parent: ?u16 = if (n.parent) |p| (if (p < j and first + p < d.len and d.nodes[first + p].kind == .frame) first + p else null) else null;
        const c = n.fill;
        _ = d.add(n.kind, n.name, .{ .x = finite(n.x), .y = finite(n.y), .w = @max(0, finite(n.w)), .h = @max(0, finite(n.h)) }, .{ .r = @truncate(c >> 24), .g = @truncate(c >> 16), .b = @truncate(c >> 8), .a = @truncate(c) }, parent) catch break;
    }
    // Then all moved by one amount, as far as the bound lets every one.
    var idx: [max_nodes]u16 = undefined;
    for (first..d.len, 0..) |k, j| idx[j] = @intCast(k);
    const added = idx[0 .. d.len - first];
    const by = d.within(added, dx, dy);
    for (added) |k| {
        d.nodes[k].rect.x += by[0];
        d.nodes[k].rect.y += by[1];
    }
    d.selected = first;
    return first;
}

pub fn sample() Document {
    var d: Document = .{};
    const frame = d.add(.frame, "Frame 1", .{ .x = 0, .y = 0, .w = 480, .h = 320 }, .hex(0xffffff), null) catch unreachable;
    _ = d.add(.rectangle, "Rectangle 1", .{ .x = 40, .y = 40, .w = 160, .h = 100 }, .hex(0x3584e4), frame) catch unreachable;
    _ = d.add(.ellipse, "Ellipse 1", .{ .x = 260, .y = 60, .w = 120, .h = 120 }, .hex(0xe66100), frame) catch unreachable;
    _ = d.add(.text, "Title", .{ .x = 40, .y = 220, .w = 200, .h = 40 }, .hex(0x241f31), frame) catch unreachable;
    return d;
}

const testing = std.testing;

test "add names nodes and refuses past max_nodes" {
    var d: Document = .{};
    const i = try d.add(.rectangle, "A very long name that is cut at thirty-two bytes", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null);
    try testing.expectEqual(0, i);
    try testing.expectEqual(max_name, d.nodes[i].name().len);
    for (1..max_nodes) |_| _ = try d.add(.rectangle, "r", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null);
    try testing.expectError(error.Full, d.add(.rectangle, "r", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null));
}

test "select takes a node or nothing, never one past the end" {
    var d = sample();
    d.select(1);
    try testing.expectEqual(1, d.selected);
    d.select(200);
    try testing.expectEqual(null, d.selected);
    d.select(null);
    try testing.expectEqual(null, d.selected);
}

test "hit finds the topmost node: a shape over its frame, the frame around it, nothing outside" {
    var d = sample();
    try testing.expectEqual(1, d.hit(50, 50));
    try testing.expectEqual(0, d.hit(5, 5));
    try testing.expectEqual(null, d.hit(-5, 5));
    try testing.expectEqual(0, d.frameAt(50, 50));
}

test "moving a frame moves what's in it; moving a shape moves it alone" {
    var d = sample();
    d.move(0, 10, 20);
    try testing.expectEqual(10, d.nodes[0].rect.x);
    try testing.expectEqual(60, d.nodes[1].rect.y);
    d.move(1, 5, 0);
    try testing.expectEqual(55, d.nodes[1].rect.x);
    try testing.expectEqual(270, d.nodes[2].rect.x);
}

test "layers list each node after its parent, with its depth" {
    var d = sample();
    _ = try d.add(.frame, "Frame 2", .{ .x = 600, .y = 0, .w = 100, .h = 100 }, .hex(0xffffff), null);
    _ = try d.add(.rectangle, "Late", .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .hex(0), 0);
    var buf: [max_nodes]u16 = undefined;
    try testing.expectEqualSlices(u16, &.{ 0, 1, 2, 3, 5, 4 }, d.layers(&buf));
    try testing.expectEqual(1, d.depth(5));
    try testing.expectEqual(0, d.depth(4));
}

test "remove takes a node out, a frame with what's in it; the rest keep their parents" {
    var d = sample();
    _ = try d.add(.rectangle, "Loose", .{ .x = 600, .y = 0, .w = 10, .h = 10 }, .hex(0), null);
    d.select(2);
    d.remove(2);
    try testing.expectEqual(4, d.len);
    try testing.expectEqualStrings("Title", d.nodes[2].name());
    try testing.expectEqual(@as(?u16, 0), d.nodes[2].parent);
    try testing.expectEqual(@as(?u16, null), d.selected);
    d.remove(0);
    try testing.expectEqual(1, d.len);
    try testing.expectEqualStrings("Loose", d.nodes[0].name());
    try testing.expectEqual(@as(?u16, null), d.nodes[0].parent);
}

test "duplicate copies a node, a frame with what's in it, offset; the copy selected" {
    var d = sample();
    const i = try d.duplicate(0, 10, 10);
    try testing.expectEqual(4, i);
    try testing.expectEqual(8, d.len);
    try testing.expectEqual(@as(f32, 10), d.nodes[4].rect.x);
    try testing.expectEqual(@as(f32, 50), d.nodes[5].rect.x);
    try testing.expectEqual(@as(?u16, 4), d.nodes[5].parent);
    try testing.expectEqualStrings("Frame 1", d.nodes[4].name());
    try testing.expectEqual(@as(?u16, 4), d.selected);
    // A shape alone stays in its frame.
    const j = try d.duplicate(1, 10, 10);
    try testing.expectEqual(@as(?u16, 0), d.nodes[j].parent);
}

test "nodes copied as ZON and pasted keep their names, fills and frames, placed where asked" {
    var d = sample();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try d.writeNodes(0, &out.writer);
    var e: Document = .{};
    _ = try e.add(.rectangle, "Other", .{ .x = 0, .y = 0, .w = 5, .h = 5 }, .hex(0), null);
    const root = try e.paste(testing.allocator, out.written(), 100, 200);
    try testing.expectEqual(1, root);
    try testing.expectEqual(5, e.len);
    try testing.expectEqualStrings("Frame 1", e.nodes[1].name());
    try testing.expectEqual(@as(f32, 100), e.nodes[1].rect.x);
    try testing.expectEqual(@as(f32, 240), e.nodes[2].rect.y);
    try testing.expectEqual(@as(?u16, 1), e.nodes[2].parent);
    try testing.expectEqual(d.nodes[2].fill, e.nodes[3].fill);
}

test "pasted ZON is untrusted: what doesn't read, nests deep or isn't nodes is refused; bad numbers and parents mended" {
    var d: Document = .{};
    try testing.expectError(error.NotNodes, d.paste(testing.allocator, "hello", 0, 0));
    try testing.expectError(error.NotNodes, d.paste(testing.allocator, ".{ .nodes = .{ .{ .{ .{ .{ .{ .{ .{ .{ .{} } } } } } } } } } }", 0, 0));
    try testing.expectError(error.NotNodes, d.paste(testing.allocator, ".{ .nodes = .{ 1 + 2 } }", 0, 0));
    _ = try d.paste(testing.allocator, ".{ .nodes = .{ .{ .kind = .rectangle, .name = \"a\", .x = 1e30, .y = 0, .w = -5, .h = 1, .fill = 0, .parent = 7 } } }", 0, 0);
    try testing.expectEqual(1, d.len);
    try testing.expectEqual(@as(?u16, null), d.nodes[0].parent);
    try testing.expectEqual(@as(f32, 0), d.nodes[0].rect.w);
    var big: std.Io.Writer.Allocating = .init(testing.allocator);
    defer big.deinit();
    try big.writer.writeAll(".{ .nodes = .{");
    for (0..300) |_| try big.writer.writeAll(".{ .kind = .text, .name = \"x\", .x = 0, .y = 0, .w = 1, .h = 1, .fill = 0, .parent = null },");
    try big.writer.writeAll("} }");
    var f: Document = .{};
    _ = try f.paste(testing.allocator, big.written(), 0, 0);
    try testing.expectEqual(max_nodes, f.len);
    // Every prefix of a good one: never a panic.
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var s = sample();
    try s.writeNodes(0, &out.writer);
    var i: usize = 0;
    while (i < out.written().len) : (i += 1) {
        var g: Document = .{};
        _ = g.paste(testing.allocator, out.written()[0..i], 0, 0) catch {};
    }
}

test "names are always UTF-8: cut on a character, a paste whose names aren't refused, a design saved and read back the same" {
    var d: Document = .{};
    // "é" (2 bytes) straddling byte 32.
    const name = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ++ "é";
    const i = try d.add(.text, name, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null);
    try testing.expect(std.unicode.utf8ValidateSlice(d.nodes[i].name()));
    try testing.expectEqualStrings(name[0..31], d.nodes[i].name());
    // Invalid bytes from any caller: never stored.
    const j = try d.add(.text, "ok\xffno", .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .hex(0), null);
    try testing.expect(std.unicode.utf8ValidateSlice(d.nodes[j].name()));
    try testing.expectError(error.NotNodes, d.paste(testing.allocator, ".{ .nodes = .{ .{ .kind = .text, .name = \"\\xff\", .x = 0, .y = 0, .w = 1, .h = 1, .fill = 0, .parent = null } } }", 0, 0));
    // Saved and read back: the same names.
    var t = testing.tmpDir(.{});
    defer t.cleanup();
    var pb: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&pb, ".zig-cache/tmp/{s}", .{t.sub_path});
    const File = @import("zui").Persisted(Stored, .{});
    {
        var f = try File.load(testing.allocator, testing.io, dir, "design.json", .{});
        defer f.deinit();
        try d.store(testing.allocator, &f.value);
        try f.save();
    }
    var f = try File.load(testing.allocator, testing.io, dir, "design.json", .{});
    defer f.deinit();
    try testing.expect(f.problem == null);
    const back = fromStored(&f.value);
    try testing.expectEqualStrings(d.nodes[i].name(), back.nodes[i].name());
    try testing.expectEqualStrings(d.nodes[j].name(), back.nodes[j].name());
}

test "a node's place stays within max_coord as it's edited, so the design reads back the same" {
    var d = sample();
    const rel = d.nodes[1].rect.x - d.nodes[0].rect.x;
    // Properties' X at its bound: what's inside stays inside the bound too.
    d.move(0, max_coord - d.nodes[0].rect.x, 0);
    for (d.all()) |n| try testing.expect(@abs(n.rect.x) <= max_coord and @abs(n.rect.y) <= max_coord);
    try testing.expectEqual(rel, d.nodes[1].rect.x - d.nodes[0].rect.x);
    _ = try d.duplicate(0, max_coord, -max_coord);
    for (d.all()) |n| try testing.expect(@abs(n.rect.x) <= max_coord and @abs(n.rect.y) <= max_coord);
    const far = try d.add(.rectangle, "Far", .{ .x = 3e6, .y = -3e6, .w = 10, .h = 10 }, .hex(0), null);
    try testing.expectEqual(max_coord, d.nodes[far].rect.x);
    var stored: Stored = .{};
    defer {
        for (stored.nodes.items) |*n| n.name.deinit(testing.allocator);
        stored.nodes.deinit(testing.allocator);
    }
    try d.store(testing.allocator, &stored);
    const back = fromStored(&stored);
    for (d.all(), back.nodes[0..back.len]) |a, b| try testing.expectEqual(a.rect, b.rect);
}

test "a paste near the bound moves every node by the same amount, keeping their places in each other" {
    var d = sample();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try d.writeNodes(0, &out.writer);
    var e: Document = .{};
    const k = try e.paste(testing.allocator, out.written(), max_coord - 20, 0);
    const rel = d.nodes[1].rect.x - d.nodes[0].rect.x;
    try testing.expectEqual(rel, e.nodes[k + 1].rect.x - e.nodes[k].rect.x);
    for (e.all()) |n| try testing.expect(@abs(n.rect.x) <= max_coord);
}
